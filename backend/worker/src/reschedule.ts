import type { Env, ScheduleItem } from "./types";
import { appendTask, ensureTaskIdentityColumn, sheetsBatchUpdate, type SheetWrite } from "./sheets";
import { readingClock } from "./reading";
import { validSleepDate } from "./health-sleep";

// N is the status provenance column. Store the move on the retired interval
// in the same Sheets batch as the continuation. No second database to reconcile.
export interface TaskMove {
  id: string;
  on: string;
  to: string;
  previous: "open" | "in_progress";
  weight?: number;
  reused?: boolean;
}

export function parseMove(cell: unknown): TaskMove | undefined {
  if (typeof cell !== "string" || !cell.startsWith("move:")) return;
  try {
    const m = JSON.parse(cell.slice(5));
    if (typeof m.id === "string" && validSleepDate(m.on) &&
        ["open","in_progress"].includes(m.previous) &&
        (validSleepDate(m.to) || ["someday","drop"].includes(m.to)) &&
        (m.weight == null || Number.isSafeInteger(m.weight))) return m;
  } catch { /* Ignore unrelated sheet notes. */ }
}

interface MoveRequest {
  id: string; today: string; date: string; taskId?: string; task: string;
  start?: string; stop?: string; to: string; undo: boolean; committed: boolean;
}

const conflict = () => Response.json({error:"Task changed. Refresh before moving it."}, {status:409});
const pending = (r: ScheduleItem) => r.status === "open" || r.status === "in_progress";
const untouched = (r: ScheduleItem) => r.status === "open" && !r.start && !r.stop && !r.actualMinutes;
const literal = (text?: string) => text ? "'" + text : "";

async function committed(env: Env, row: ScheduleItem, day: string) {
  const plans = env.DAY_PLAN_COORDINATOR;
  const response = await plans.get(plans.idFromName("primary")).fetch(new Request("https://plans/plans?date=" + day));
  if (!response.ok) throw Error("Could not verify the saved plan");
  const result = await response.json<{plans:{blocks:{kind:string;sourceKey?:string}[]}[]}>();
  return result.plans.some(p => p.blocks.some(b => b.kind === "task" &&
    (b.sourceKey === "row:" + row.rowId || (row.taskId && b.sourceKey === "task:" + row.taskId))));
}

export async function reschedule(env: Env, rows: ScheduleItem[], row: ScheduleItem, body: MoveRequest) {
  const {today} = readingClock(env.TIME_ZONE ?? "Europe/Berlin");
  const n = row.rowNumber;
  const {id, to} = body;
  if (typeof to !== "string" || typeof body.undo !== "boolean" || typeof body.committed !== "boolean") return conflict();
  if (typeof id !== "string" || !/^[a-f0-9-]{36}$/i.test(id) || today !== body.today ||
      row.date !== body.date || row.task !== body.task || row.start !== body.start || row.stop !== body.stop ||
      (row.date !== "someday" && (!validSleepDate(row.date) || row.date < today)) ||
      (to !== "drop" && to !== "someday" && (!validSleepDate(to) || to < today)) || to === row.date) return conflict();

  const siblings = rows.filter(r => row.taskId && r.taskId === row.taskId && r !== row);
  const others = siblings.filter(r => pending(r) && (r.date >= today || (r.start && !r.stop)));
  const move = row.move;
  const result = (source: ScheduleItem, next?: ScheduleItem, removed?: string) => Response.json({source,next,removed});
  if (move?.id === id && move.to === to && move.on === today) {
    const next = others.find(r => r.date === to && (move.reused || r.sourceId === id));
    if (others.length !== (to === "drop" ? 0 : 1) || (to !== "drop" && (!next || !untouched(next)))) return conflict();
    if (!body.undo) return result(row,next);
    const writes: SheetWrite[] = [{range:"schedule!L"+n+":N"+n,values:[[move.previous,"",""]]}];
    if (next && !move.reused) {
      if (next.task !== row.task || next.category !== row.category || next.comment !== row.comment ||
          next.priority !== row.priority || next.estimateMinutes !== row.estimateMinutes || next.delay ||
          next.plannedStart || next.plannedStop) return conflict();
      writes.push({range:"schedule!L"+next.rowNumber+":N"+next.rowNumber,values:[["cancelled","","move_undone"]]});
    }
    await sheetsBatchUpdate(env,writes);
    return result({...row,status:move.previous,move:undefined},move.reused ? next : undefined,move.reused ? undefined : next?.rowId);
  }
  if (move || row.taskId !== body.taskId || body.undo || !pending(row) || (!!row.start !== !!row.stop) ||
      (!row.start && row.actualMinutes) || (row.start && row.date !== today) ||
      rows.some(r => r.move?.id === id)) return conflict();
  // Early work may already have its original future row. Do not fork it.
  const reuse = row.source === "work_ahead" && others.length === 1 && others[0].date === to && untouched(others[0]);
  if (others.length && !reuse) return conflict();

  const inPlan = row.date === today && (body.committed === true || await committed(env,row,today));
  const history: TaskMove = { id, on:today, to, previous:row.status as TaskMove["previous"],
    weight:inPlan ? Math.max(0, row.unsnoozedPriority ?? row.adjustedPriority ?? 0) : undefined,
    reused:reuse || undefined };
  const taskId = row.taskId || crypto.randomUUID();
  const status = row.start ? "logged" : "cancelled";
  const updates: SheetWrite[] = [{range:"schedule!L"+n+":N"+n,values:[[status,"","move:"+JSON.stringify(history)]]}];
  if (!row.taskId) {
    await ensureTaskIdentityColumn(env);
    updates.push({range:"schedule!U"+n,values:[[taskId]]});
  }
  const source: ScheduleItem = {...row,taskId,status,move:history};
  if (to === "drop" || reuse) {
    await sheetsBatchUpdate(env,updates);
    return result(source, reuse ? others[0] : undefined);
  }
  const next = await appendTask(env, {taskId,date:to,task:literal(row.task),category:literal(row.category),
    comment:literal(row.comment),priority:row.priority,estimateMinutes:row.estimateMinutes,status:"open",
    source:"rescheduled",sourceId:id},undefined,updates);
  return result(source,next);
}
