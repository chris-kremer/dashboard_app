import { reschedule } from "./reschedule";
import { retirePlan, type SheetWrite, appendTask, buildTaskPatchValues, completeTask, readScheduleRow, patchTask, ensureTaskIdentityColumn, parseSchedule, readSnapshot, sheetsBatchUpdate, getAccessToken, SHEET_RANGES } from "./sheets";
import { annotateReading, isBook, readingClock, readingLedger, reconcileReading, representative } from "./reading";
import { validSleepDate } from "./health-sleep";
import { workoutImport } from "./workouts";
import type { Env, ScheduleItem } from "./types";

export interface ProjectCompletionTask { title: string; estimateMinutes: number; priority: number }
export interface Project { id: string; name: string; category: string; deadline?: string; closed: boolean; completionTask?: ProjectCompletionTask | null; readingPolicy?: boolean | null }
export interface TaskGroup { id: string; projectId: string; parentId?: string; name: string }
export interface Membership { taskId: string; projectId?: string; groupId?: string; resolution?: "done" | "discarded"; checklist?: Array<{ id: string; title: string; done: boolean }> }
export interface ProjectDocument { revision: number; projects: Project[]; groups: TaskGroup[]; memberships: Membership[] }
const empty = (): ProjectDocument => ({ revision: 0, projects: [], groups: [], memberships: [] });

/** Same logical-task selection as the apps; unresolved past/future work blocks a follow-up. */
export function needsCompletionTask(document: ProjectDocument, project: Project, schedule: ScheduleItem[], today: string): boolean {
  if (project.closed || !project.completionTask) return false;
  return document.memberships.filter(m => m.projectId === project.id).every(m => {
    if (m.resolution) return true;
    const related = schedule.filter(r => r.taskId === m.taskId);
    const movedDays = new Set(related.filter(r => r.move).map(r => r.date));
    const rows = related.filter(r => r.move?.to === "drop" ||
      (!r.move && !(r.status === "logged" && movedDays.has(r.date))));
    const current = rows.filter(r => r.date === today).sort((a, b) => b.rowNumber - a.rowNumber);
    const future = rows.filter(r => r.date > today).sort((a, b) => a.date.localeCompare(b.date) || b.rowNumber - a.rowNumber);
    const past = rows.filter(r => r.date < today).sort((a, b) => b.date.localeCompare(a.date) || b.rowNumber - a.rowNumber);
    const task = current[0] ?? future[0] ?? past[0];
    return task?.status === "done" || task?.status === "cancelled" || task?.move?.to === "drop";
  });
}

interface PendingCompletionTask { projectId: string; taskId: string; date: string; category: string; template: ProjectCompletionTask }

export function validateDocument(value: ProjectDocument): void {
  if (!value || !Number.isInteger(value.revision) || !Array.isArray(value.projects) || !Array.isArray(value.groups) || !Array.isArray(value.memberships)) throw new Error("Invalid project document");
  if (JSON.stringify(value).length > 750_000) throw new Error("Project document too large");
  const ids = new Set<string>();
  for (const item of [...value.projects, ...value.groups]) {
    if (typeof item.id !== "string" || !item.id || ids.has(item.id) || typeof item.name !== "string" || !item.name.trim() || item.name.length > 300) throw new Error("Project/group IDs and names must be unique and nonempty");
    ids.add(item.id);
  }
  const projects = new Set(value.projects.map(p => p.id));
  for (const p of value.projects) {
    if (typeof p.closed !== "boolean" || typeof p.category !== "string" || (p.deadline && !/^\d{4}-\d{2}-\d{2}$/.test(p.deadline))) throw new Error("Invalid project fields");
    if (p.readingPolicy != null && typeof p.readingPolicy !== "boolean") throw new Error("Invalid reading policy");
    const task = p.completionTask;
    if (task != null && (typeof task !== "object" || typeof task.title !== "string" || !task.title.trim() || task.title.length > 300 || !Number.isInteger(task.estimateMinutes) || task.estimateMinutes < 1 || task.estimateMinutes > 1440 || !Number.isInteger(task.priority) || task.priority < 1 || task.priority > 10)) throw new Error("Invalid project completion task");
  }
  const groups = new Map(value.groups.map(g => [g.id, g]));
  for (const group of value.groups) {
    if (!projects.has(group.projectId)) throw new Error("Group project not found");
    const visited = new Set([group.id]);
    let parent = group.parentId;
    while (parent) {
      const candidate = groups.get(parent);
      if (!candidate || candidate.projectId !== group.projectId || visited.has(parent)) throw new Error("Groups must form a tree within one project");
      visited.add(parent); parent = candidate.parentId;
    }
  }
  const tasks = new Set<string>();
  for (const m of value.memberships) {
    if (typeof m.taskId !== "string" || !m.taskId || tasks.has(m.taskId) || (m.projectId && !projects.has(m.projectId)) || (m.groupId && (!m.projectId || groups.get(m.groupId)?.projectId !== m.projectId))) throw new Error("Invalid task membership");
    if (m.resolution && !["done", "discarded"].includes(m.resolution)) throw new Error("Invalid resolution");
    if (m.checklist && (!Array.isArray(m.checklist) || m.checklist.some(i => !i.id || typeof i.title !== "string" || !i.title.trim() || typeof i.done !== "boolean") || new Set(m.checklist.map(i => i.id)).size !== m.checklist.length)) throw new Error("Invalid checklist");
    tasks.add(m.taskId);
  }
}

export async function readProjectSchedule(env: Env): Promise<ScheduleItem[]> {
  const token = await getAccessToken(env);
  const response = await fetch(`https://sheets.googleapis.com/v4/spreadsheets/${env.SPREADSHEET_ID}/values/${encodeURIComponent(SHEET_RANGES.schedule)}?valueRenderOption=UNFORMATTED_VALUE&dateTimeRenderOption=SERIAL_NUMBER`, { headers: { Authorization: `Bearer ${token}` } });
  if (!response.ok) throw new Error(`Project schedule read failed: ${response.status}`);
  return parseSchedule((await response.json<{ values?: unknown[][] }>()).values ?? []);
}

/** One serialized metadata writer, independent from notification state. */
export class ProjectCoordinator {
  constructor(private state: DurableObjectState, private env: Env) {}

  private async reconcile(document: ProjectDocument, schedule?: ScheduleItem[]): Promise<ScheduleItem[]> {
    let pending = await this.state.storage.get<PendingCompletionTask[]>("pendingCompletionTasks") ?? [];
    if (!pending.length && !document.projects.some(p => p.readingPolicy || (!p.closed && p.completionTask))) return schedule ?? [];
    schedule ??= await readProjectSchedule(this.env);
    const today = readingClock(this.env.TIME_ZONE ?? "Europe/Berlin").today;
    await reconcileReading(document, schedule, today, this.state.storage, this.env);
    for (const project of document.projects) {
      let next = pending.find(p => p.projectId === project.id);
      if (!next && !project.readingPolicy && needsCompletionTask(document, project, schedule, today)) {
        next = { projectId: project.id, taskId: crypto.randomUUID(), date: today, category: project.category, template: { ...project.completionTask! } };
        pending.push(next);
        // Persist the identity before the Sheet write. A lost response/restart
        // recovers the same row instead of spawning another occurrence.
        await this.state.storage.put("pendingCompletionTasks", pending);
      }
      if (!next) continue;
      if (!schedule.some(r => r.taskId === next!.taskId)) {
        const row = await appendTask(this.env, { date: next.date, task: next.template.title, category: next.category,
          priority: next.template.priority, estimateMinutes: next.template.estimateMinutes, taskId: next.taskId, source: "project_completion" });
        schedule.push(row);
      }
      if (!document.memberships.some(m => m.taskId === next!.taskId)) {
        document.memberships.push({ taskId: next.taskId, projectId: next.projectId });
        document.revision += 1;
        await this.state.storage.put("document", document);
      }
      pending = pending.filter(p => p.taskId !== next!.taskId);
      await this.state.storage.put("pendingCompletionTasks", pending);
    }
    annotateReading(document, schedule, this.env.TIME_ZONE ?? "Europe/Berlin");
    return schedule;
  }

  private async afterTaskWrite(document: ProjectDocument): Promise<ScheduleItem[]> {
    try { return await this.reconcile(document); } catch {
      // The user's completed task remains successful. The saved follow-up ID
      // is recovered on the next project/snapshot refresh.
      console.warn("Project follow-up will retry on refresh");
      return [];
    }
  }

  // Serialized with every other schedule mutation. Resolve against live Sheet
  // rows so simultaneous starts and retries after a lost response reuse one row.
  private async startInterval(document: ProjectDocument, n: number, body: any, resumeOnly: boolean): Promise<Response> {
    const {today} = readingClock(this.env.TIME_ZONE ?? "Europe/Berlin");
    const conflict = () => Response.json({error:"This task changed. Refresh before starting it."}, {status:409});
    if (body.today !== today || typeof body.start !== "string" || !/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(body.start)) return conflict();
    const rows = await readProjectSchedule(this.env);
    const task = rows.find(r => r.rowNumber === n);
    if (!task || task.move || task.date !== body.date || task.task !== body.task || task.taskId !== body.taskId ||
        document.memberships.some(m => m.taskId === task.taskId && m.resolution)) return conflict();
    const resume = task.date === today && !!task.start && !!task.stop;
    if (resumeOnly ? !resume : resume && task.source !== "work_ahead") return conflict();
    if (!resume && !(task.date > today && validSleepDate(task.date) && task.status === "open" &&
                     !task.start && !task.stop && !task.actualMinutes)) return conflict();
    if (task.taskId && rows.some(r => r.taskId === task.taskId && r.date < today &&
        r.status === "in_progress" && r.start && !r.stop)) return conflict();
    const moved = task.taskId && rows.some(r => r.taskId === task.taskId && r.date === today && r.move);
    const current = task.taskId ? rows.filter(r => !r.move && r.taskId === task.taskId && r.date === today &&
      !(moved && r.status === "logged"))
      .sort((a,b) => b.rowNumber - a.rowNumber)[0] : undefined;
    if (current && current !== task) {
      if ((!resumeOnly && current.source !== "work_ahead") || current.status !== "in_progress" || !current.start || current.stop) return conflict();
      return Response.json(current);
    }
    const related: SheetWrite[] = [];
    if (resume) {
      if (task.status !== "in_progress" || body.start < task.stop!) return conflict();
      related.push(...buildTaskPatchValues(n, {status:"logged"}));
    }
    const taskId = task.taskId || crypto.randomUUID();
    if (!task.taskId) related.push({range:"schedule!U" + n, values:[[taskId]]});
    // Sheets writes are USER_ENTERED. Treat copied fields as literal text.
    const literal = (s?: string) => s ? "'" + s : "";
    const created = await appendTask(this.env, {
      taskId, date:today, task:literal(task.task), category:literal(task.category), comment:literal(task.comment),
      priority:task.priority, estimateMinutes:task.estimateMinutes, start:body.start, status:"in_progress",
      source:resume && task.source !== "work_ahead" ? "watch_resume" : "work_ahead",
      sourceId:resume ? (task.source === "work_ahead" ? task.sourceId : task.rowId) : task.date + "/" + task.rowId
    }, undefined, related);
    const refreshed = await this.afterTaskWrite(document);
    return Response.json(refreshed.find(r => r.rowId === created.rowId) ?? created, {status:201});
  }

  private async readingPatch(document: ProjectDocument, rowNumber: number, body: any): Promise<ScheduleItem> {
    const schedule = await readProjectSchedule(this.env);
    const row = schedule.find(r => r.rowNumber === rowNumber);
    const membership = document.memberships.find(m => m.taskId === row?.taskId);
    const project = document.projects.find(p => p.id === membership?.projectId && p.readingPolicy && !p.closed);
    if (!row || row.move || !membership || !project || !isBook(row.task) || row.source === "project_completion" || row.status === "cancelled") {
      throw new Error("Select a reading project book");
    }
    const rows = schedule.filter(r => r.taskId === row.taskId);
    const {today, minute} = readingClock(this.env.TIME_ZONE ?? "Europe/Berlin");
    if ("readingMinutesLeft" in body) {
      const left = body.readingMinutesLeft;
      const elapsed = [...readingLedger(rows, today, minute).values()].reduce((sum,n) => sum+n, 0);
      if (membership.resolution || !Number.isSafeInteger(left) || left < 0 || !Number.isSafeInteger(left + elapsed)
          || Object.keys(body).length !== 1) throw new Error("Invalid remaining reading minutes");
      const current = representative(rows,today)!;
      const updated = await patchTask(this.env, current.rowNumber, {estimateMinutes:elapsed + left});
      const refreshed = await this.afterTaskWrite(document);
      return refreshed.find(r => r.rowId === updated.rowId) ?? updated;
    }
    if (body.finishBook !== true || Object.keys(body).some(k => !["finishBook","stop"].includes(k)) ||
        ("stop" in body && (typeof body.stop !== "string" || !/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(body.stop)))) {
      throw new Error("Invalid book finish");
    }
    if (!membership.resolution) {
      const localTime = `${String(Math.floor(minute/60)).padStart(2,"0")}:${String(minute%60).padStart(2,"0")}`;
      const updates = [];
      for (const copy of rows) {
        if (copy.move || copy.bookFinished || copy.status === "cancelled" || (copy !== row && copy.date < today)) continue;
        if (copy.date > today && copy.status === "open" && !copy.start && !copy.stop && !copy.actualMinutes &&
            rows.some(r => r.source === "work_ahead")) {
          updates.push(retirePlan(copy));
          continue;
        }
        const stop = copy.start && !copy.stop && (copy === row || copy.date === today) ? body.stop ?? localTime : undefined;
        updates.push(...buildTaskPatchValues(copy.rowNumber, {status:"finished", ...(stop ? {stop} : {})}));
        Object.assign(copy, {status:"done", bookFinished:true}, stop ? {stop} : {});
      }
      if (updates.length) await sheetsBatchUpdate(this.env, updates);
      membership.resolution = "done";
      document.revision++;
      const pending = await this.state.storage.get<PendingCompletionTask[]>("pendingCompletionTasks") ?? [];
      const existing = document.memberships.some(m => m.projectId === project.id && !m.resolution && (() => {
        const r = representative(schedule.filter(r => r.taskId === m.taskId), today);
        return r?.source === "project_completion" && ["open", "in_progress"].includes(r.status);
      })());
      if (project.completionTask && !existing && !pending.some(p => p.projectId === project.id)) {
        pending.push({projectId:project.id, taskId:crypto.randomUUID(), date:today, category:project.category, template:project.completionTask});
      }
      await this.state.storage.put({document, pendingCompletionTasks:pending});
    }
    const refreshed = await this.afterTaskWrite(document);
    return refreshed.find(r => r.rowId === row.rowId) ?? row;
  }

  async fetch(request: Request): Promise<Response> {
    return this.state.blockConcurrencyWhile(async () => {
      const document = await this.state.storage.get<ProjectDocument>("document") ?? empty();
      const path = new URL(request.url).pathname;
      const response = (body: unknown, status = 200) => Response.json(body, { status });
      try {
        if (path === "/snapshot" && request.method === "GET") {
          const date = new URL(request.url).searchParams.get("date") ?? new Date().toISOString().slice(0, 10);
          if (!validSleepDate(date)) return response({ error: "invalid_date" }, 400);
          const snapshot = await readSnapshot(this.env, date, async schedule => {
            try { await this.reconcile(document, schedule); }
            catch { console.warn("Project follow-up will retry on refresh"); }
          });
          try {
            const id = this.env.NUDGE_COORDINATOR.idFromName("primary");
            const result = await this.env.NUDGE_COORDINATOR.get(id).fetch(new Request(`https://nudge/health-sleep?date=${encodeURIComponent(date)}`));
            if (!result.ok) throw new Error("Health sleep unavailable");
            const health = await result.json<{ sleep?: unknown; appleSleepScore?: number }>();
            return response({ ...snapshot, healthSleep: health.sleep ?? null, appleSleepScore: health.appleSleepScore });
          } catch {
            return response({ ...snapshot, healthSleepError: "Health sleep could not be loaded. Try refreshing again." });
          }
        }
        // All app schedule writes use the same coordinator, preventing two creates
        // from calculating and overwriting the same next Sheet row.
        if (path === "/tasks" && request.method === "POST") {
          const body: any = await request.json();
          if (body.source === "work_ahead") return response({error:"Use the work-ahead action"},400);
          if (String(body.status).trim().toLowerCase() === "finished") throw new Error("Use finishBook to finish a book");
          const match = body.source === "healthkit-workout"
            ? workoutImport(await readProjectSchedule(this.env), body) : undefined;
          if (match?.existing) return response(match.existing, 200);
          // iOS sends a placeholder 30 min per segment. These are actuals, not more planned work.
          const entry = match ? { ...body, estimateMinutes: undefined, priority: undefined } : body;
          const row = await appendTask(this.env, entry, match?.plan);
          const schedule = await this.afterTaskWrite(document);
          return response(schedule.find(r => r.rowId === row.rowId) ?? row, 201);
        }
        const moving = path.match(/^\/tasks\/(\d+)\/move$/);
        if (moving && request.method === "POST") {
          const rows = await readProjectSchedule(this.env);
          const row = rows.find(r => r.rowNumber === Number(moving[1]));
          if (!row || document.memberships.some(m => m.taskId === row.taskId && m.resolution))
            return response({error:"Task changed"},409);
          return await reschedule(this.env, rows, row, await request.json());
        }
        const interval = path.match(/^\/tasks\/(\d+)\/(work-ahead|resume)$/);
        if (interval && request.method === "POST") {
          return await this.startInterval(document, Number(interval[1]), await request.json(), interval[2] === "resume");
        }
        const task = path.match(/^\/tasks\/(\d+)(\/complete)?$/);
        if (task) {
          const body: any = await request.json();
          if (request.method === "PATCH" && !task[2]) {
            if (String(body.status).trim().toLowerCase() === "finished") throw new Error("Use finishBook to finish a book");
            if ("finishBook" in body || "readingMinutesLeft" in body) {
              return response(await this.readingPatch(document, Number(task[1]), body));
            }
            if (body.source === "work_ahead") return response({error:"Use the work-ahead action"},400);
            if ("status" in body || "start" in body || "stop" in body || "source" in body || "sourceId" in body) {
              const existing = await readScheduleRow(this.env, Number(task[1]));
              if (!existing || existing.move) return response({error:"Task no longer available"}, 409);
              if (existing.source === "work_ahead" && (existing.status === "done" || existing.status === "logged" ||
                  "start" in body || "source" in body || "sourceId" in body || body.status === "done" || (existing.stop && body.stop && body.stop !== existing.stop))) {
                return response({error:"Refresh the early session before changing it."}, 409);
              }
              if (existing?.bookFinished) return response({error:"Book already finished"}, 409);
            }
            if ("task" in body) {
              const existing = (await readProjectSchedule(this.env)).find(r => r.rowNumber === Number(task[1]));
              if (!body.expectedTaskId || !existing || existing.taskId !== body.expectedTaskId || existing.task !== body.expectedTask) {
                return response({ error: "This task changed. Refresh before renaming it." }, 409);
              }
            }
            const row = await patchTask(this.env, Number(task[1]), body);
            const schedule = await this.afterTaskWrite(document);
            return response(schedule.find(r => r.rowId === row.rowId) ?? row);
          }
          if (request.method === "POST" && task[2]) {
            // Older clients stop, then complete in a separate request. A retry
            // must not lengthen an archived interval or undo a terminal marker.
            let stop = body.stop;
            const existing = await readScheduleRow(this.env, Number(task[1]));
            if (!existing || existing.move) return response({error:"Task no longer available"},409);
            let reading = false;
            if (document.projects.some(p => p.readingPolicy)) {
              const member = document.memberships.find(m => m.taskId === existing.taskId);
              if (member && isBook(existing.task) && document.projects.some(p => p.id === member.projectId && p.readingPolicy)) {
                reading = true;
                if (existing.bookFinished || member.resolution) return response(existing);
                stop = existing.stop ?? stop;
              }
            }
            const related: SheetWrite[] = [];
            if (existing.source === "work_ahead" && !reading) {
              if (existing.status === "done") return response(existing);
              if (existing.status !== "in_progress" || !existing.taskId || !existing.start) return response({error:"Session changed"},409);
              stop = existing.stop ?? stop;
              if (typeof stop !== "string" || !/^(?:[01]\d|2[0-3]):[0-5]\d$/.test(stop) ||
                  (existing.date === readingClock(this.env.TIME_ZONE ?? "Europe/Berlin").today && stop < existing.start))
                return response({error:"Invalid session end"},409);
              const copies = (await readProjectSchedule(this.env)).filter(r => r.taskId === existing.taskId);
              for (const copy of copies) {
                if (copy.date > existing.date && copy.status === "open" && !copy.start && !copy.stop && !copy.actualMinutes)
                  related.push(retirePlan(copy));
              }
            }
            const row = await completeTask(this.env, Number(task[1]), body.source ?? "ios", stop, existing, related);
            const schedule = await this.afterTaskWrite(document);
            return response(schedule.find(r => r.rowId === row.rowId) ?? row);
          }
          return response({ error: "Method not allowed" }, 405);
        }
        if (path === "/projects/reconcile" && request.method === "POST") {
          await this.reconcile(document);
          return response({ ok: true });
        }
        if (request.method === "GET") {
          const schedule = await readProjectSchedule(this.env);
          await this.reconcile(document, schedule);
          return response({ ...document, schedule });
        }
        const body: any = await request.json();
        if (body.revision !== document.revision) return response({ error: "Projects changed elsewhere. Refresh and try again." }, 409);
        if (request.method === "PUT" && path === "/projects") {
          // Older apps do not know this optional field. Preserve the stored
          // rule when they save other metadata; explicit null removes it.
          if (Array.isArray(body.projects)) body.projects = body.projects.map((p: Project) => ({ ...p,
            readingPolicy: p.readingPolicy === undefined ? document.projects.find(old => old.id === p.id)?.readingPolicy : p.readingPolicy,
            completionTask: p.completionTask === undefined ? document.projects.find(old => old.id === p.id)?.completionTask : p.completionTask }));
          validateDocument(body);
          // A normal metadata save must not detach an existing task silently.
          const next: ProjectDocument = { revision: document.revision + 1, projects: body.projects, groups: body.groups, memberships: body.memberships };
          await this.state.storage.put("document", next);
          const schedule = await readProjectSchedule(this.env);
          await this.reconcile(next, schedule);
          return response({ ...next, schedule });
        }
        if (request.method === "POST" && path === "/projects/link") {
          if (!Array.isArray(body.rows) || body.rows.length < 1 || body.rows.length > 100) throw new Error("Select 1–100 tasks");
          const p = document.projects.find(p => p.id === body.projectId && !p.closed);
          if ((body.projectId && !p) || (body.groupId && !document.groups.some(g => g.id === body.groupId && g.projectId === p?.id))) throw new Error("Invalid destination");
          // Validate all row fingerprints before any write; never guess by title.
          const rows: ScheduleItem[] = [];
          const schedule = await readProjectSchedule(this.env);
          for (const ref of body.rows) {
            if (!Number.isInteger(ref.rowNumber) || ref.rowNumber < 2) throw new Error("Invalid row");
            const row = schedule.find(row => row.rowNumber === ref.rowNumber);
            if (!row || row.task !== ref.task || row.date !== ref.date || (ref.taskId && row.taskId !== ref.taskId)) return response({ error: "A Sheet row moved or changed. Refresh before assigning it." }, 409);
            rows.push(row);
          }
          const updates: Array<{ range: string; values: unknown[][] }> = [];
          for (const row of rows) {
            const taskId = row.taskId || crypto.randomUUID();
            if (!row.taskId) updates.push({ range: `schedule!U${row.rowNumber}`, values: [[taskId]] });
            const old = document.memberships.find(m => m.taskId === taskId);
            const m = { ...old, taskId, projectId: p?.id, groupId: body.groupId || undefined, resolution: undefined };
            document.memberships = document.memberships.filter(m => m.taskId !== taskId).concat(m);
          }
          if (updates.length) {
            await ensureTaskIdentityColumn(this.env);
            await sheetsBatchUpdate(this.env, updates);
          }
        } else if (request.method === "POST" && path === "/projects/resolve") {
          const m = document.memberships.find(m => m.taskId === body.taskId);
          if (!m || !["keep", "done", "discarded"].includes(body.action)) throw new Error("Invalid clarification");
          const today = new Intl.DateTimeFormat("en-CA", { timeZone: this.env.TIME_ZONE ?? "Europe/Berlin" }).format(new Date());
          const rows = (await readProjectSchedule(this.env)).filter(r => r.taskId === m.taskId).sort((a, b) => b.date.localeCompare(a.date) || b.rowNumber - a.rowNumber);
          const last = rows[0];
          if (!last || rows.some(r => r.date >= today) || !["open", "in_progress"].includes(last.status)) return response({ error: "This task is no longer missing. Refresh its project." }, 409);
          if (body.action === "keep") {
            await appendTask(this.env, { date: today, task: last.task, category: last.category, comment: last.comment, priority: last.priority, estimateMinutes: last.estimateMinutes, taskId: m.taskId });
            delete m.resolution;
          } else m.resolution = body.action;
        } else return response({ error: "Not found" }, 404);
        document.revision += 1;
        await this.state.storage.put("document", document);
        const schedule = await readProjectSchedule(this.env);
        await this.reconcile(document, schedule);
        return response({ ...document, schedule });
      } catch (error) {
        return response({ error: error instanceof Error ? error.message : "Project operation failed" }, 400);
      }
    });
  }
}