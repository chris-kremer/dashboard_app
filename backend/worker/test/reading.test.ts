import { describe, expect, it } from "vitest";
import { annotateReading, readingLedger, readingReminderKey, isBook } from "../src/reading";
import type { ProjectDocument } from "../src/projects";
import type { ScheduleItem } from "../src/types";
const now=new Date("2026-10-31T11:45:00Z");
const row=(overrides:Partial<ScheduleItem>={}):ScheduleItem=>({rowId:"schedule-3",rowNumber:3,date:"2026-10-31",task:"A Book (Author)",category:"Personal",estimateMinutes:360,status:"open",taskId:"book",...overrides});
const doc:ProjectDocument={revision:0,projects:[{id:"reading",name:"Reading",category:"Personal",closed:false,readingPolicy:true,completionTask:{title:"Look for your next book",estimateMinutes:20,priority:2}}],groups:[],memberships:[{taskId:"book",projectId:"reading"}]};
describe("full-book reading estimates",()=>{
 it("recognizes parentheses and square brackets, leaving ordinary tasks alone",()=>{
  expect(isBook("Title (Author)")).toBe(true); expect(isBook("Title [Author]")).toBe(true);
  expect(isBook("Look for your next book")).toBe(false); expect(isBook("(Author)")).toBe(false);
 });
 it("keeps the full estimate and reports 330 minutes read yesterday",()=>{
  const rows=[row({rowId:"old",date:"2026-10-30",start:"08:00",stop:"13:30",status:"logged"}),row()];
  annotateReading(doc,rows,"Europe/Berlin",now);
  expect(rows[1].estimateMinutes).toBe(360); expect(rows[1].readingProgress?.loggedBeforeDateMinutes).toBe(330);
  expect(rows[1].readingProgress?.loggedOnDateMinutes).toBe(0);
 });
 it("counts multiple sessions and unions overlapping rows without merging another book's title",()=>{
  const rows=[row({rowId:"a",start:"09:00",stop:"09:30",status:"logged"}),row({rowId:"b",start:"09:15",stop:"09:45",status:"logged"}),row(),row({taskId:"other",start:"06:00",stop:"07:00",status:"logged"})];
  annotateReading(doc,rows,"Europe/Berlin",now); expect(rows[2].readingProgress?.loggedOnDateMinutes).toBe(45);
 });
 it("includes the running interval but ignores historical unfinished starts",()=>{
  const rows=[row({rowNumber:2,rowId:"old",date:"2026-10-30",start:"01:00",status:"in_progress"}),row({rowId:"live",start:"12:00",status:"in_progress"})];
  annotateReading(doc,rows,"Europe/Berlin",now); expect(rows[1].readingProgress).toMatchObject({loggedBeforeDateMinutes:0,loggedOnDateMinutes:45,liveRowId:"live",liveStart:"12:00"});
 });
 it("does not cap unrelated projects or tasks without author brackets",()=>{
  const rows=[row({taskId:"unrelated"}),row({task:"Look for your next book"})]; annotateReading(doc,rows,"Europe/Berlin",now);
  expect(rows.every(r=>!r.readingProgress)).toBe(true);
 });
 it("requires every unfinished book to have strictly less than an hour, including future books",()=>{
  // Reminder time uses the actual clock; stopped historical intervals remain fixed.
  const rows=[row({date:"2000-01-01",rowId:"old",start:"08:00",stop:"13:00",status:"logged"}),row({date:"2999-01-01"})];
  expect(readingReminderKey(doc,doc.projects[0],rows,"Europe/Berlin")).toBeUndefined();
  rows[0].stop="13:01"; expect(readingReminderKey(doc,doc.projects[0],rows,"Europe/Berlin")).toBe("book");
  rows.push(row({date:"2999-01-01",taskId:"another",estimateMinutes:undefined}));
  const d=structuredClone(doc);d.memberships.push({taskId:"another",projectId:"reading"});
  expect(readingReminderKey(d,d.projects[0],rows,"Europe/Berlin")).toBeUndefined();
 });
 it("ignores cancelled time",()=>expect([...readingLedger([row({start:"08:00",stop:"09:00",status:"cancelled"})],"2026-10-31",765).values()]).toEqual([]));
});
