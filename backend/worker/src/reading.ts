import { appendTask, patchTask } from "./sheets";
import type { Env, ScheduleItem } from "./types";
import type { ProjectDocument } from "./projects";

export function representative(rows: ScheduleItem[], today: string): ScheduleItem | undefined {
  rows = rows.filter(r => !r.move || r.move.to === "drop");
  const current = rows.filter(r => r.date === today).sort((a,b) => b.rowNumber-a.rowNumber);
  return current.find(r => r.status === "in_progress" && r.start && !r.stop)
    ?? current.find(r => r.status !== "cancelled") ?? current[0]
    ?? rows.filter(r => r.date > today).sort((a,b) => a.date.localeCompare(b.date) || b.rowNumber-a.rowNumber)[0]
    ?? rows.filter(r => r.date < today).sort((a,b) => b.date.localeCompare(a.date) || b.rowNumber-a.rowNumber)[0];
}
export function isBook(title: string): boolean { return /^\s*\S(?:.*\S)?\s*(?:\([^()]+\)|\[[^\[\]]+\])\s*$/.test(title); }
const minutes = (s?: string) => { const m = s?.match(/^(\d{1,2}):(\d{2})$/); return m && +m[1]<24 && +m[2]<60 ? +m[1]*60 + +m[2] : undefined; };
function union(intervals: [number,number][]): number {
  let end=-1, total=0;
  for(const [a,b] of intervals.sort((a,b)=>a[0]-b[0])) { total+=Math.max(0,b-Math.max(a,end)); end=Math.max(end,b); }
  return total;
}
export function readingLedger(rows: ScheduleItem[], today: string, nowMinute: number): Map<string,number> {
  const days=new Map<string,[number,number][]>();
  const live=representative(rows,today);
  for(const row of rows) {
    if(row.status === "cancelled") continue;
    const a=minutes(row.start), b=minutes(row.stop);
    let end=b;
    if(a!==undefined && b===undefined && row===live && row.date===today && row.status==="in_progress") end=nowMinute;
    if(a===undefined || end===undefined) continue;
    const intervals=days.get(row.date) ?? [];
    if (end < a && b !== undefined) {
      intervals.push([a,1440]);
      const next=new Date(row.date+"T12:00:00Z");next.setUTCDate(next.getUTCDate()+1);
      const key=next.toISOString().slice(0,10), tail=days.get(key)??[];tail.push([0,end]);days.set(key,tail);
    } else if(end >= a) intervals.push([a,end]);
    days.set(row.date,intervals);
  }
  return new Map([...days].map(([day,intervals])=>[day,union(intervals)]));
}
export function readingClock(timeZone: string, now=new Date()) {
  const parts=new Intl.DateTimeFormat("en-CA",{timeZone,year:"numeric",month:"2-digit",day:"2-digit",hour:"2-digit",minute:"2-digit",hourCycle:"h23"}).formatToParts(now);
  const p=(type:string)=>parts.find(p=>p.type===type)!.value;
  return { today:`${p("year")}-${p("month")}-${p("day")}`, minute:+p("hour")*60 + +p("minute"), calculatedAt:new Date(Math.floor(now.getTime()/60000)*60000).toISOString() };
}
export function annotateReading(document: ProjectDocument, schedule: ScheduleItem[], timeZone: string, now=new Date()): void {
  const clock=readingClock(timeZone,now);
  for(const project of document.projects.filter(p=>p.readingPolicy)) {
    for(const m of document.memberships.filter(m=>m.projectId===project.id)) {
      const rows=schedule.filter(r=>r.taskId===m.taskId), task=representative(rows,clock.today);
      if(!task || !isBook(task.task)) continue;
      const ledger=readingLedger(rows,clock.today,clock.minute);
      const live=task.date===clock.today && task.status==="in_progress" && !task.stop && minutes(task.start)!==undefined && minutes(task.start)!<=clock.minute ? task : undefined;
      for(const row of rows) row.readingProgress={
        loggedBeforeDateMinutes:[...ledger].filter(([day])=>day<row.date).reduce((s,[,v])=>s+v,0),
        loggedOnDateMinutes:ledger.get(row.date)??0,
        calculatedAt:clock.calculatedAt, liveRowId:live?.rowId, liveDate:live?.date,
        liveStart:live?.start
      };
    }
  }
}

// Only enrolled UUIDs can return from an entirely historical, terminal ledger.
// A completed book from before session tracking must stay completed.
interface ActiveBook { priority?: number; date: string }
const pendingRow = (r: ScheduleItem) => r.status === "open" || r.status === "in_progress";

export async function reconcileReading(document: ProjectDocument, schedule: ScheduleItem[], today: string,
                                       storage: DurableObjectStorage, env: Env) {
  const projects = new Set(document.projects.filter(p => p.readingPolicy && !p.closed).map(p => p.id));
  const previous = await storage.get<Map<string, ActiveBook>>("activeReadingBooks") ?? new Map<string, ActiveBook>();
  const active = new Map<string, ActiveBook>();
  const appends: Partial<ScheduleItem>[] = [];
  const edits: Array<{row: ScheduleItem; patch: {status?: string; priority?: number}}> = [];
  for (const m of document.memberships) {
    if (!m.projectId || !projects.has(m.projectId)) continue;
    const rows = schedule.filter(r => r.taskId === m.taskId).sort((a,b) => b.date.localeCompare(a.date) || b.rowNumber-a.rowNumber);
    // External rollover can race a finish. Never leave a new open copy behind.
    if (rows.some(r => r.bookFinished)) {
      for (const row of rows.filter(r => r.date >= today && pendingRow(r))) edits.push({row, patch:{status:"finished"}});
      continue;
    }
    if (m.resolution) continue;
    // A deliberately deferred book must not get an automatic continuation.
    if (rows.some(r => r.move) && !rows.some(r => r.date === today && pendingRow(r)) &&
        (rows.some(r => r.date > today && pendingRow(r)) || rows.some(r => r.move?.to === "drop"))) continue;
    const pastAndToday = rows.filter(r => r.date <= today);
    const task = pastAndToday.find(r => r.status !== "cancelled");
    if (!task || !isBook(task.task) || task.source === "project_completion") continue;
    const prior = previous.get(m.taskId);
    const current = rows.filter(r => r.date === today);
    if (!current.length && !prior) continue;
    if (current.length && current.every(r => r.status === "cancelled")) continue;
    const priority = task.priority || prior?.priority || pastAndToday.find(r => r.priority)?.priority || task.priority;
    active.set(m.taskId, {priority, date:today});
    // Yesterday’s blank continuation must not remain in the all-date open
    // list. Retain the row and any recorded interval, never cancel its time.
    if (prior && prior.date < today) {
      for (const row of pastAndToday.filter(r => r.date === prior.date && pendingRow(r) && (!r.start || r.stop))) {
        edits.push({row, patch:{status:"logged"}});
      }
    }
    // Use only stopped intervals to decide whether to hide a continuation. A
    // running timer must stay reachable even when it crosses the daily cap.
    const ledger = readingLedger(pastAndToday, today, 0);
    const spent = ledger.get(today) ?? 0;
    const before = [...ledger].reduce((sum, [date, minutes]) => date < today ? sum + minutes : sum, 0);
    const leftAtDawn = (task.estimateMinutes ?? 0) - before;
    const allowance = leftAtDawn > 0 ? Math.min(60, leftAtDawn) : 60;
    const stopped = current.some(r => r.status === "done" || r.status === "logged" || (pendingRow(r) && r.stop));
    const available = current.filter(r => pendingRow(r) && !r.stop);
    const running = available.find(r => r.status === "in_progress" && r.start);
    const keep = running ?? (spent < allowance ? available[0] : undefined);
    const desired = stopped || spent > 0 ? 0 : priority;
    for (const row of current.filter(pendingRow)) {
      if (row.stop) edits.push({row, patch:{status:"logged"}});
      else if (row !== keep) edits.push({row, patch:{status:"cancelled"}});
      else if (row.priority !== desired) edits.push({row, patch:{priority:desired}});
    }
    if (!keep && spent < allowance) {
      appends.push({date:today, task:task.task, category:task.category, comment:task.comment,
        priority:desired, estimateMinutes:task.estimateMinutes, taskId:m.taskId});
    }
  }
  // Persist the normal priority before any Sheet write, including a lost
  // append response or a day with no open row because the cap was reached.
  if (active.size !== previous.size || [...active].some(([id, book]) => previous.get(id)?.date !== book.date || previous.get(id)?.priority !== book.priority)) {
    await storage.put("activeReadingBooks", active);
  }
  for (const {row,patch} of edits) Object.assign(row, await patchTask(env,row.rowNumber,patch));
  for (const body of appends) schedule.push(await appendTask(env,body));
}