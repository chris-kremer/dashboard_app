import type { ScheduleItem } from "./types";
import type { ProjectDocument, Project } from "./projects";

export function representative(rows: ScheduleItem[], today: string): ScheduleItem | undefined {
  return rows.filter(r => r.date === today).sort((a,b) => b.rowNumber-a.rowNumber)[0]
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
export function readingBooks(document: ProjectDocument, project: Project, schedule: ScheduleItem[], today: string) {
  return document.memberships.filter(m=>m.projectId===project.id && !m.resolution).flatMap(m=> {
    const rows=schedule.filter(r=>r.taskId===m.taskId), task=representative(rows,today);
    return task && isBook(task.task) && !["done","cancelled","logged"].includes(task.status) ? [{task,rows}] : [];
  });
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
export function readingReminderKey(document: ProjectDocument, project: Project, schedule: ScheduleItem[], timeZone:string): string | undefined {
  if(project.closed || !project.completionTask) return undefined;
  const clock=readingClock(timeZone), books=readingBooks(document,project,schedule,clock.today);
  if(books.some(({task,rows})=>task.estimateMinutes===undefined || task.estimateMinutes - [...readingLedger(rows,clock.today,clock.minute).values()].reduce((a,b)=>a+b,0)>=60)) return undefined;
  return books.map(b=>b.task.taskId!).sort().join("|") || "empty";
}
