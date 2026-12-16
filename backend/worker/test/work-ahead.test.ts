import { afterEach, beforeEach, expect, it, vi } from "vitest";
import { ProjectCoordinator } from "../src/projects";
import type { Env, TrackerSnapshot } from "../src/types";

const today = "2026-12-16", date = "2026-12-17";
const start = { date, today, task: "Draft", taskId: "stable", start: "09:00" };
function plan(id = "stable") {
  return Object.assign(Array(21).fill(""), {0: date, 1: "Draft", 2: "Work", 3: "=literal notes", 4: 2,
    5: 30, 11: "open", 14: "14:00", 15: "14:30", 20: id});
}
let savedBlocks: object[] = [];
let rows: any[][], batches: number, loseResponse: boolean, coordinator: ProjectCoordinator;
function send(path: string, body?: unknown, method = body ? "POST" : "GET") {
  return coordinator.fetch(new Request("https://fixture" + path, { method, body: JSON.stringify(body) }));
}
async function snapshot(day: string) {
  return await (await send("/snapshot?date=" + day)).json() as TrackerSnapshot;
}

beforeEach(() => {
  vi.useFakeTimers({toFake:["Date"]});
  vi.setSystemTime(new Date(today + "T11:00:00Z"));
  savedBlocks = [];
  rows = [plan(), plan("independent")]; batches = 0; loseResponse = false;
  let queue = Promise.resolve();
  coordinator = new ProjectCoordinator({storage:{get: async () => undefined}, blockConcurrencyWhile(fn:()=>Promise<Response>) {
    const next = queue.then(fn); queue = next.then(()=>{}); return next;
  }} as unknown as DurableObjectState, { DAY_PLAN_COORDINATOR: {
    idFromName: () => ({}), get: () => ({ fetch: async () => Response.json({plans:[{blocks:savedBlocks}]}) })
  } as unknown as DurableObjectNamespace, SPREADSHEET_ID:"fixture", GOOGLE_SERVICE_ACCOUNT_JSON:'{"private_key":""}' } as Env);
  vi.spyOn(crypto.subtle,"importKey").mockResolvedValue({} as CryptoKey);
  vi.spyOn(crypto.subtle,"sign").mockResolvedValue(new ArrayBuffer(4));
  vi.stubGlobal("fetch", async (url:string, init:RequestInit) => {
    if (url.includes("oauth2.googleapis.com")) return Response.json({access_token:"test",expires_in:3600});
    if (url.includes("values:batchGet")) return Response.json({valueRanges:[{values:rows}]});
    if (url.endsWith("values:batchUpdate")) {
      batches++;
      for (const {range, values} of JSON.parse(String(init.body)).data) {
        const [, col, n] = range.match(/!([A-U])(\d+)/);
        const row = rows[+n-2] ??= [];
        for (const [i,v] of values[0].entries()) row[col.charCodeAt(0)-65+i] =
          typeof v === "string" && v.startsWith("'") ? v.slice(1) : v;
      }
      if (loseResponse) { loseResponse = false; throw Error("lost response"); }
      return Response.json({});
    }
    const range = decodeURIComponent(new URL(url).pathname.split("/").pop()!);
    const single = range.match(/!A(\d+):U\d+$/);
    return Response.json({values: range.endsWith("!U1") ? [["task_id"]] : range.endsWith("!A:A") ?
      [["Date"], ...rows.map(r=>[r[0]])] : single ? [rows[+single[1]-2]] : rows});
  });
});
afterEach(() => {vi.useRealTimers(); vi.restoreAllMocks(); vi.unstubAllGlobals();});

it("keeps actual work separate, retries safely, and closes only the matching future task", async () => {
  loseResponse = true;
  expect((await send("/tasks/2/work-ahead", start)).ok).toBe(false);
  const responses = await Promise.all([1,2].map(() => send("/tasks/2/work-ahead", {...start,start:"09:02"})));
  for (const r of responses) expect(await r.json()).toMatchObject({date:today, start:"09:00", rowNumber:4,
    comment:"=literal notes", taskId:"stable", sourceId:date+"/schedule:2", status:"in_progress"});
  expect(rows[0]).toEqual(plan());
  expect(batches).toBe(1);
  expect((await send("/tasks/4",{stop:"09:10",status:"in_progress"},"PATCH")).ok).toBe(true);
  expect((await snapshot(date)).openTasks.filter(r=>r.taskId==="stable").map(r=>r.rowNumber)).toEqual([2]);
  const resume = {...start, date:today, start:"10:00"};
  const resumed = await Promise.all([1,2].map(() => send("/tasks/4/work-ahead",resume)));
  for (const r of resumed) expect(await r.json()).toMatchObject({rowNumber:5, start:"10:00",sourceId:date+"/schedule:2"});
  expect((await send("/tasks/4/complete",{stop:"10:01"})).status).toBe(409);
  expect((await send("/tasks/5",{stop:"10:15",status:"in_progress"},"PATCH")).ok).toBe(true);
  loseResponse = true;
  expect((await send("/tasks/5/complete",{stop:"10:30"})).ok).toBe(false);
  expect(await (await send("/tasks/5/complete",{stop:"11:00"})).json()).toMatchObject({stop:"10:15",status:"done"});
  expect(batches).toBe(5);
  expect(rows[0][0]).toBe(date);
  expect(rows[0].slice(9,12)).toEqual(["","","cancelled"]);
  expect(rows[0].slice(13,16)).toEqual(["completed_early","14:00","14:30"]);
  expect(rows[1]).toEqual(plan("independent"));
  expect(rows.slice(2).map(r=>r.slice(9,12))).toEqual([["09:00","09:10","logged"],["10:00","10:15","done"]]);
  expect((await snapshot(today)).schedule.map(r=>r.status)).toEqual(["logged","done"]);
  const tomorrow = await snapshot(date);
  expect(tomorrow.schedule.map(r=>r.taskId)).toEqual(["independent"]);
  expect(tomorrow.completedEarlyKeys).toEqual(["task:stable","row:schedule:2"]);
  expect((await send("/tasks/2/work-ahead", start)).ok).toBe(false);
  expect((await send("/tasks/5",{status:"in_progress",stop:"11:50"},"PATCH")).status).toBe(409);
  expect(batches).toBe(5);
});

it("resumes a paused ordinary Watch task once and keeps the first interval", async () => {
  rows[0] = Object.assign(plan(), {0:today,9:"08:00",10:"08:20",11:"in_progress"});
  const input = {...start, date:today};
  const calls = await Promise.all([1,2].map(() => send("/tasks/2/resume",input)));
  for (const r of calls) expect(await r.json()).toMatchObject({rowNumber:4,start:"09:00",source:"watch_resume",taskId:"stable"});
  expect(rows[0].slice(9,12)).toEqual(["08:00","08:20","logged"]);
  expect(batches).toBe(1);
  expect((await send("/tasks/3/resume",start)).status).toBe(409);
  expect(batches).toBe(1);
});

it("safely assigns a legacy ID and leaves planned fields on the original", async () => {
  rows[0][20] = "";
  const result = await send("/tasks/2/work-ahead",{...start,taskId:undefined});
  expect(result.ok).toBe(true);
  expect(rows[0][20]).toBeTruthy();
  expect(rows[2][20]).toBe(rows[0][20]);
  expect(rows[2].slice(14,17)).toEqual(["","",""]);
  expect(batches).toBe(1);
});

it("rejects stale rows, invalid dates and conflicts without changing a cell", async () => {
  for (const change of [{task:"Other"},{taskId:"unrelated"},{date:today},{today:date},{start:"27:01"}])
    expect((await send("/tasks/2/work-ahead",{...start,...change})).status).toBe(409);
  rows.push(Object.assign(plan(), {0:today,11:"done"}));
  expect((await send("/tasks/2/work-ahead",start)).status).toBe(409);
  expect(batches).toBe(0);
});

const move = {id:"a87ba5f3-ce71-4836-bae5-84590b53a45d",today,date:today,task:"Draft",taskId:"stable",to:date,committed:true,undo:false};
it("moves once despite a lost response, freezes plan points, and restores the original on undo",async()=>{
  rows[0][0]=today;rows[0][6]=12;
  loseResponse=true;
  expect((await send("/tasks/2/move",move)).ok).toBe(false);
  const retry=await send("/tasks/2/move",move);
  expect(await retry.json()).toMatchObject({source:{move:{weight:12}},next:{date,taskId:"stable",comment:"=literal notes"}});
  expect(batches).toBe(1);
  expect((await snapshot(today)).openTasks.filter(r=>r.taskId==="stable").map(r=>r.date)).toEqual([date]);
  expect((await send("/tasks/2/complete",{stop:"11:00"})).status).toBe(409);
  expect((await send("/tasks/2/move",{...move,undo:true})).ok).toBe(true);
  expect((await snapshot(today)).openTasks.filter(r=>r.taskId==="stable").map(r=>r.date)).toEqual([today]);
  expect((await snapshot(date)).schedule.map(r=>r.taskId)).toEqual(["independent"]);
});
it("never moves a running timer or overwrites later work, and keeps paused time today",async()=>{
  Object.assign(rows[0],{0:today,9:"09:00",11:"in_progress"});
  const paused={...move,start:"09:00",stop:"09:13",to:"someday"};
  expect((await send("/tasks/2/move",{...move,start:"09:00"})).status).toBe(409);
  rows[0][10]="09:13";
  expect((await send("/tasks/2/move",paused)).ok).toBe(true);
  const s=await snapshot(today);
  expect(s.schedule[0]).toMatchObject({status:"logged",start:"09:00",stop:"09:13"});
  expect(s.openTasks.find(r=>r.taskId==="stable")).toMatchObject({date:"someday",status:"open"});
  rows[2][1]="Revised name";
  expect((await send("/tasks/2/move",{...paused,undo:true})).status).toBe(409);
  expect(batches).toBe(1);
});
it("rejects competing destinations, stale identities and past dates",async()=>{
  rows[0][0]=today;
  for (const change of [{taskId:"other"},{task:"other"},{to:"2026-02-01"},{to:"2027-02-29"}])
    expect((await send("/tasks/2/move",{...move,...change})).status).toBe(409);
  const results=await Promise.all([send("/tasks/2/move",move),
    send("/tasks/2/move",{...move,id:crypto.randomUUID(),to:"drop"})]);
  expect(results.map(r=>r.status)).toEqual([200,409]);
  expect(batches).toBe(1);
});

it("consults the saved plan even from a stale client and leaves unplanned moves unweighted", async()=>{
  rows[0][0]=today;rows[0][6]=18;
  savedBlocks=[{kind:"task",sourceKey:"task:stable"}];
  const response=await send("/tasks/2/move",{...move,committed:false});
  expect(await response.json()).toMatchObject({source:{move:{weight:18}}});
  const bring={...move,id:crypto.randomUUID(),date,to:today,committed:false};
  const moved=await send("/tasks/4/move",bring);
  expect(moved.ok).toBe(true);
  expect((await snapshot(today)).openTasks.filter(r=>r.taskId==="stable").map(r=>r.date)).toEqual([today]);
  savedBlocks=[];
  const dropped=await send("/tasks/5/move",{...move,id:crypto.randomUUID(),committed:false,to:"drop"});
  expect((await dropped.json() as any).source.move.weight).toBeUndefined();
  expect((await snapshot(today)).openTasks.filter(r=>r.taskId==="stable")).toEqual([]);
});

it("returns a paused early start to the original day without duplicating its future row",async()=>{
  await send("/tasks/2/work-ahead",start);
  await send("/tasks/4",{stop:"09:10",status:"in_progress"},"PATCH");
  const input={...move,start:"09:00",stop:"09:10"};
  expect(await (await send("/tasks/4/move",input)).json()).toMatchObject({source:{move:{reused:true}},next:{rowNumber:2}});
  expect(rows).toHaveLength(3);
  expect((await send("/tasks/4/move",{...input,undo:true})).ok).toBe(true);
  expect(rows[0]).toEqual(plan());
});

it("assigns identity to a legacy row, supports Someday and rejects undo after work starts",async()=>{
  rows[0]=plan("");rows[0][0]=today;
  const input={...move,taskId:undefined,to:"someday"};
  const r=await send("/tasks/2/move",input);
  expect(r.ok).toBe(true);
  expect(rows[0][20]).toBeTruthy();
  expect(rows[2][20]).toBe(rows[0][20]);
  rows[2][9]="12:00";rows[2][11]="in_progress";
  expect((await send("/tasks/2/move",{...input,undo:true})).status).toBe(409);
});
