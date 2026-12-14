import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Env } from "../src/types";
import { ProjectCoordinator } from "../src/projects";
import worker from "../src/index";

const fixture = vi.hoisted(() => ({ rows: [] as unknown[][], writes: 0, failAfterAppend: false }));
vi.mock("../src/sheets", async importOriginal => {
  const actual = await importOriginal<typeof import("../src/sheets")>();
  return { ...actual, getAccessToken: async () => "fixture-token", ensureTaskIdentityColumn: async () => {},
    readSnapshot: async (env: unknown, date: string, prepare?: (schedule: any[]) => Promise<void>) => {
      const rows = actual.parseSchedule(fixture.rows);
      if (prepare) await prepare(rows);
      return { date, schedule: rows.filter(r => r.date === date), openTasks: rows.filter(r => r.status === "open") };
    },
    sheetsBatchUpdate: async (env: unknown, updates: Array<{ range: string; values: unknown[][] }>) => {
      for (const update of updates) {
        const [, col, n] = update.range.match(/!([A-U])(\d+)/)!;
        fixture.rows[Number(n)-2][col.charCodeAt(0)-65] = update.values[0][0]; fixture.writes++;
      }
    },
    appendTask: async (env: unknown, body: any) => {
      const row = Array(21).fill(""); row[0] = body.date; row[1] = body.task; row[2] = body.category; row[4] = body.priority; row[5] = body.estimateMinutes; row[17] = body.source; row[20] = body.taskId;
      fixture.rows.push(row); fixture.writes++;
      if (fixture.failAfterAppend) { fixture.failAfterAppend = false; throw new Error("Lost Sheet write response"); }
      return actual.parseSchedule([row], fixture.rows.length + 1)[0];
    },
    readScheduleRow: async (env: unknown, n: number) => actual.parseSchedule([fixture.rows[n-2]], n)[0],
    completeTask: async (env: unknown, rowNumber: number, source: string, stop?: string) => {
      if (stop) fixture.rows[rowNumber - 2][10] = stop;
      fixture.rows[rowNumber - 2][11] = "done";
      return actual.parseSchedule([fixture.rows[rowNumber - 2]], rowNumber)[0];
    },
    patchTask: async (env: unknown, rowNumber: number, body: any) => {
      for (const update of actual.buildTaskPatchValues(rowNumber,body)) {
        fixture.rows[rowNumber-2][update.range.split("!")[1].charCodeAt(0)-65] = update.values[0][0];
      }
      if (body.task) fixture.rows[rowNumber - 2][1] = body.task;
      return actual.parseSchedule([fixture.rows[rowNumber - 2]], rowNumber)[0];
    }
  };
});

function coordinator(storage = new Map<string, unknown>()) {
  let queue = Promise.resolve();
  return new ProjectCoordinator({
    storage: { get: async (k: string) => structuredClone(storage.get(k)), put: async (k: string | Record<string,unknown>, v: unknown) => {
      if (typeof k === "string") storage.set(k, structuredClone(v));
      else for (const [key,value] of Object.entries(k)) storage.set(key,structuredClone(value));
    } },
    blockConcurrencyWhile: (f: () => Promise<Response>) => {
      const next = queue.then(f); queue = next.then(() => {}, () => {}); return next;
    }
  } as unknown as DurableObjectState, { SPREADSHEET_ID: "fixture", TIME_ZONE: "Europe/Berlin" } as Env);
}
const request = (path: string, method = "GET", body?: unknown) => new Request("https://fixture" + path, { method, ...(body ? { body: JSON.stringify(body) } : {}) });
const document = () => ({ revision: 0, projects: [{ id: "p", name: "Paper", category: "Work", closed: false }], groups: [], memberships: [] });

describe("project coordinator persistence and safe mutations", () => {
  beforeEach(() => {
    fixture.rows = []; fixture.writes = 0; fixture.failAfterAppend = false;
    vi.stubGlobal("fetch", vi.fn(async () => Response.json({ values: fixture.rows })));
  });
  it("rejects stale metadata without losing saved projects", async () => {
    const c = coordinator();
    expect((await c.fetch(request("/projects", "PUT", document()))).status).toBe(200);
    expect((await c.fetch(request("/projects", "PUT", document()))).status).toBe(409);
    const saved: any = await (await c.fetch(request("/projects"))).json();
    expect(saved.projects[0].name).toBe("Paper"); expect(saved.revision).toBe(1);
  });
  it("verifies row fingerprints before stamping IDs", async () => {
    const row = Array(21).fill(""); row[0] = "2026-09-28"; row[1] = "Original"; fixture.rows = [row];
    const c = coordinator(); await c.fetch(request("/projects", "PUT", document()));
    const bad = { revision: 1, projectId: "p", rows: [{ rowNumber: 2, task: "Different", date: "2026-09-28" }] };
    expect((await c.fetch(request("/projects/link", "POST", bad))).status).toBe(409);
    expect(fixture.writes).toBe(0);
    bad.rows[0].task = "Original";
    const good: any = await (await c.fetch(request("/projects/link", "POST", bad))).json();
    expect(good.memberships[0].taskId).toBe(fixture.rows[0][20]);
    expect(good.revision).toBe(2);
  });
  it("keep is not replayed and does not rewrite historical status", async () => {
    const row = Array(21).fill(""); row[0] = "2000-01-01"; row[1] = "Missing"; row[20] = "logical"; fixture.rows = [row];
    const c = coordinator(); const doc: any = document(); doc.memberships = [{ projectId: "p", taskId: "logical" }];
    await c.fetch(request("/projects", "PUT", doc));
    const resolve = { revision: 1, taskId: "logical", action: "keep" };
    expect((await c.fetch(request("/projects/resolve", "POST", resolve))).status).toBe(200);
    expect((await c.fetch(request("/projects/resolve", "POST", resolve))).status).toBe(409);
    expect(fixture.rows).toHaveLength(2); expect(fixture.rows[0][11]).toBe("");
    expect(fixture.rows[1][20]).toBe("logical");
  });
  it("done and discarded resolutions do not modify Sheet history", async () => {
    const row = Array(21).fill(""); row[0] = "2000-01-01"; row[1] = "Missing"; row[20] = "logical"; fixture.rows = [row];
    const c = coordinator(); const doc: any = document(); doc.memberships = [{ projectId: "p", taskId: "logical" }];
    await c.fetch(request("/projects", "PUT", doc));
    const result: any = await (await c.fetch(request("/projects/resolve", "POST", { revision: 1, taskId: "logical", action: "done" }))).json();
    expect(result.memberships[0].resolution).toBe("done"); expect(fixture.writes).toBe(0);
  });

  const reading = () => ({ ...document(), projects: [{ ...document().projects[0], name: "Reading", category: "Personal",
    completionTask: { title: "look for new book", estimateMinutes: 20, priority: 2 } }] });

  it("seeds an empty persistent project once, links the task, and keeps it open", async () => {
    const c = coordinator();
    const result: any = await (await c.fetch(request("/projects", "PUT", reading()))).json();
    expect(result.projects[0].closed).toBe(false);
    expect(result.schedule).toHaveLength(1);
    expect(result.schedule[0]).toMatchObject({ task: "look for new book", category: "Personal", estimateMinutes: 20, priority: 2, status: "open" });
    expect(result.memberships).toEqual([{ projectId: "p", taskId: result.schedule[0].taskId }]);
    await Promise.all(Array.from({ length: 12 }, () => c.fetch(request("/projects"))));
    expect(fixture.writes).toBe(1);
  });

  it("finishing the last task creates exactly one new occurrence, including repeated completion requests", async () => {
    const c = coordinator();
    await c.fetch(request("/projects", "PUT", reading()));
    const oldId = fixture.rows[0][20];
    await Promise.all(Array.from({ length: 5 }, () => c.fetch(request("/tasks/2/complete", "POST", { source: "test" }))));
    const result: any = await (await c.fetch(request("/projects"))).json();
    expect(fixture.rows).toHaveLength(2);
    expect(result.schedule[0].status).toBe("done");
    expect(result.schedule[1].taskId).not.toBe(oldId);
    expect(result.memberships).toHaveLength(2);
    expect(result.projects[0].closed).toBe(false);
  });

  it("recovers a lost Sheet response after a coordinator restart without duplicating the follow-up", async () => {
    const storage = new Map<string, unknown>(); const c = coordinator(storage);
    fixture.failAfterAppend = true;
    expect((await c.fetch(request("/projects", "PUT", reading()))).status).toBe(400);
    expect(fixture.rows).toHaveLength(1);
    const restarted = coordinator(storage);
    const recovered: any = await (await restarted.fetch(request("/projects"))).json();
    expect(recovered.memberships[0].taskId).toBe(fixture.rows[0][20]);
    expect(fixture.writes).toBe(1);
    expect(storage.get("pendingCompletionTasks")).toEqual([]);
  });

  it("recovers a metadata write failure after the Sheet append without duplicating it", async () => {
    const storage = new Map<string, unknown>(); const c = coordinator(storage);
    const realSet = storage.set.bind(storage);
    vi.spyOn(storage, "set").mockImplementation((key, value) => {
      if (key === "document" && (value as any).memberships.length) throw new Error("Storage temporarily unavailable");
      return realSet(key, value);
    });
    expect((await c.fetch(request("/projects", "PUT", reading()))).status).toBe(400);
    vi.mocked(storage.set).mockRestore();
    const recovered: any = await (await coordinator(storage).fetch(request("/projects"))).json();
    expect(recovered.memberships).toHaveLength(1); expect(fixture.writes).toBe(1);
  });

  it.each(["2000-01-01", "2999-01-01"])("does not spawn while unresolved past/future work exists (%s)", async date => {
    const row = Array(21).fill(""); row[0] = date; row[1] = "Read book"; row[20] = "book"; fixture.rows = [row];
    const doc: any = reading(); doc.memberships = [{ projectId: "p", taskId: "book" }];
    const c = coordinator(); await c.fetch(request("/projects", "PUT", doc));
    await c.fetch(request("/projects/reconcile", "POST"));
    expect(fixture.writes).toBe(0);
  });

  it("detects completion outside the apps and preserves rules through older app metadata saves", async () => {
    const c = coordinator();
    const first: any = await (await c.fetch(request("/projects", "PUT", reading()))).json();
    delete first.projects[0].completionTask;
    const saved: any = await (await c.fetch(request("/projects", "PUT", first))).json();
    expect(saved.projects[0].completionTask).toEqual(reading().projects[0].completionTask);
    fixture.rows[0][11] = "done";
    await c.fetch(request("/projects/reconcile", "POST"));
    expect(fixture.rows).toHaveLength(2);
  });

  it("does not seed closed projects or ordinary projects", async () => {
    const c = coordinator(); const doc = reading(); doc.projects[0].closed = true;
    await c.fetch(request("/projects", "PUT", doc));
    expect(fixture.writes).toBe(0);
    const saved: any = await (await c.fetch(request("/projects"))).json();
    saved.projects[0].closed = false; saved.projects[0].completionTask = null;
    await c.fetch(request("/projects", "PUT", saved));
    expect(fixture.writes).toBe(0);
  });

  it("includes the follow-up in a snapshot before the Projects tab has been opened", async () => {
    const c = coordinator(); await c.fetch(request("/projects", "PUT", reading()));
    fixture.rows[0][11] = "done"; // Another device/Sheet writer completed it.
    const env = { APP_API_TOKEN: "fixture-token", PROJECT_COORDINATOR: { idFromName: () => "primary", get: () => c },
      NUDGE_COORDINATOR: { idFromName: () => "primary", get: () => ({ fetch: async () => Response.json({ sleep: null }) }) } } as unknown as Env;
    const response = await worker.fetch(new Request("https://fixture/snapshot", { headers: { Authorization: "Bearer fixture-token" } }), env);
    const snapshot: any = await response.json();
    expect(response.status).toBe(200);
    expect(snapshot.openTasks).toHaveLength(1);
    expect(snapshot.openTasks[0]).toMatchObject({ task: "look for new book", estimateMinutes: 20, priority: 2 });
  });

  it("still reports successful completion if the follow-up must retry later", async () => {
    const c = coordinator(); await c.fetch(request("/projects", "PUT", reading()));
    fixture.failAfterAppend = true;
    expect((await c.fetch(request("/tasks/2/complete", "POST", { source: "test" }))).status).toBe(200);
    const recovered: any = await (await c.fetch(request("/projects"))).json();
    expect(recovered.memberships).toHaveLength(2);
    expect(fixture.rows).toHaveLength(2);
  });

  it("renames only the verified logical task and rejects moved or changed rows", async () => {
    const c = coordinator(); await c.fetch(request("/projects", "PUT", reading()));
    const original = [...fixture.rows[0]];
    const body = { task: "Look for new book", expectedTask: "look for new book", expectedTaskId: "wrong" };
    expect((await c.fetch(request("/tasks/2", "PATCH", body))).status).toBe(409);
    expect(fixture.rows[0]).toEqual(original);
    body.expectedTaskId = original[20] as string;
    expect((await c.fetch(request("/tasks/2", "PATCH", body))).status).toBe(200);
    expect(fixture.rows[0][1]).toBe("Look for new book");
    expect(fixture.rows[0].filter((_, i) => i !== 1)).toEqual(original.filter((_, i) => i !== 1));
    expect((await c.fetch(request("/tasks/2", "PATCH", body))).status).toBe(409);
  });
});


describe("reading sessions", () => {
  const storage = new Map<string, unknown>();
  const day = "2026-10-31";
  const tomorrow = () => vi.setSystemTime(new Date("2026-10-31T23:15:00Z"));
  const book = (date = day, status = "in_progress", stop = "") => {
    const row = Array(21).fill("");
    Object.assign(row, {0: date, 1: "Title (Author)", 2: "Personal", 4: 6, 5: 360, 9: "10:00", 10: stop, 11: status, 20: "book"});
    return row;
  };
  const get = async (c = coordinator(storage)) => (await c.fetch(request("/projects"))).json<any>();
  const patch = async (body: unknown, row = 2) => coordinator(storage).fetch(request(`/tasks/${row}`, "PATCH", body));
  beforeEach(() => {
    vi.useFakeTimers({toFake:["Date"]}); vi.setSystemTime(new Date("2026-10-31T09:15:00Z"));
    storage.clear(); storage.set("document", {revision:0,projects:[{id:"reading",name:"Reading",category:"Personal",closed:false,readingPolicy:true,
      completionTask:{title:"Look for your next book",estimateMinutes:20,priority:2}}],groups:[],memberships:[{taskId:"book",projectId:"reading"}]});
    fixture.rows = [book()]; fixture.writes = 0; fixture.failAfterAppend = false;
    vi.stubGlobal("fetch",vi.fn(async()=>Response.json({values:fixture.rows})));
  });
  afterEach(() => vi.useRealTimers());
  it.each(["in_progress", "logged", "done", undefined])("archives stop (%s), preserves ledger and only creates one open continuation", async status => {
    const c = coordinator(storage);
    expect((await patch({status, stop:"10:15"})).ok).toBe(true);
    if (!status) await c.fetch(request("/tasks/2/complete", "POST", {stop:"10:15"}));
    await Promise.all([get(c), get(c)]);
    const {schedule} = await get();
    expect(schedule).toHaveLength(2);
    expect(schedule[0]).toMatchObject({start:"10:00", stop:"10:15", status:status === "done" || !status ? "done" : "logged"});
    expect(schedule[1]).toMatchObject({date:day, taskId:"book", priority:0, estimateMinutes:360, status:"open", readingProgress:{loggedOnDateMinutes:15}});
    expect(schedule[1].start).toBeUndefined();
  });
  it("resumes at normal priority after cap and continues beyond the estimate", async () => {
    fixture.rows[0][5] = 60;
    await patch({stop:"10:15",status:"logged"});
    await patch({start:"11:00",status:"in_progress"},3);
    await coordinator(storage).fetch(request("/tasks/3/complete", "POST", {stop:"11:45"}));
    expect((await get()).schedule).toHaveLength(2);
    tomorrow(); await get(); const {schedule} = await get();
    expect(schedule).toHaveLength(3);
    expect(schedule[2]).toMatchObject({date:"2026-11-01",priority:6,estimateMinutes:60,status:"open",readingProgress:{loggedBeforeDateMinutes:60,loggedOnDateMinutes:0}});
  });
  it("does not offer a zero-minute continuation when the final short allocation is spent", async () => {
    fixture.rows[0][5] = 15;
    await patch({stop:"10:15",status:"logged"});
    expect((await get()).schedule).toHaveLength(1);
    tomorrow();
    expect((await get()).schedule[1]).toMatchObject({priority:6,status:"open",readingProgress:{loggedBeforeDateMinutes:15}});
  });
  it("restores an existing zero-priority rollover copy without appending another",async()=>{
    await patch({stop:"10:15",status:"logged"});
    const copy = [...fixture.rows[1]]; copy[0]="2026-11-01"; fixture.rows.push(copy); tomorrow();
    const {schedule}=await get(); expect(schedule).toHaveLength(3); expect(schedule[2].priority).toBe(6);
  });
  it("does not revive a legacy finished book or auto-generate a reminder",async()=>{
    fixture.rows=[book("2026-10-30","done","10:15")]; await get(); expect(fixture.writes).toBe(0);
  });
  it("uses cumulative union plus minutes left, including live time",async()=>{
    fixture.rows.push(book("2026-10-30","done","10:30"));
    expect(await (await patch({readingMinutesLeft:120})).json()).toMatchObject({estimateMinutes:165});
    for (const readingMinutesLeft of [-1, 0.1, "3", null]) expect((await patch({readingMinutesLeft})).status).toBe(400);
    expect(fixture.rows[0][5]).toBe(165);
  });
  it("finishes explicitly once, including a running interval, and retries the same lost reminder",async()=>{
    expect((await patch({finishBook:true,stop:"26:77"})).status).toBe(400);
    fixture.failAfterAppend=true;
    await patch({finishBook:true,stop:"10:15"});
    expect(fixture.rows).toHaveLength(2);
    await patch({finishBook:true,stop:"10:20"}); tomorrow();
    const saved=await get();expect(saved.schedule).toHaveLength(2);
    expect(saved.memberships[0].resolution).toBe("done");
    expect(saved.schedule[0]).toMatchObject({status:"done",stop:"10:15"});
    expect(saved.schedule[1]).toMatchObject({task:"Look for your next book",source:"project_completion"});
  });
  it("rejects reading mutations for ordinary tasks", async()=>{
    fixture.rows[0][1]="Ordinary";
    for(const body of [{finishBook:true},{readingMinutesLeft:15}]) expect((await patch(body)).status).toBe(400);
  });
  it("keeps a manually restored continuation low and restores its base priority on a cold rollover",async()=>{
    const original=book(day,"done","10:15"); original[4]=2;
    const manual=book(day,"open"); manual[4]=0; manual[9]="";
    fixture.rows=[original,manual];
    expect((await get()).schedule[1].priority).toBe(0);
    storage.delete("activeReadingBooks"); tomorrow();
    const copy=[...manual]; copy[0]="2026-11-01"; fixture.rows.push(copy);
    expect((await get()).schedule[2].priority).toBe(2);
  });
  it("marks today's copies finished for external rollover while exposing done to clients", async()=>{
    await patch({stop:"10:15",status:"done"});
    const result = await patch({finishBook:true},3);
    expect(await result.json()).toMatchObject({status:"done",readingProgress:{loggedOnDateMinutes:15}});
    expect(fixture.rows.slice(0,2).map(row=>row[11])).toEqual(["finished","finished"]);
    tomorrow(); const copy=book("2026-11-01","open");copy[9]="";fixture.rows.push(copy);
    expect((await get()).schedule.at(-1).status).toBe("done");
  });
  it("does not revive a finished marker even without membership resolution",async()=>{
    fixture.rows=[book(day,"finished","10:15")];
    const {schedule}=await get(); expect(schedule).toHaveLength(1);expect(schedule[0].status).toBe("done");
    tomorrow();expect((await get()).schedule).toHaveLength(1);
  });
  it("suppresses a duplicate copy after cap but resumes next day",async()=>{
    const extra=book(day,"open");extra[9]="";fixture.rows=[book(day,"done","11:00"),extra];
    expect((await get()).schedule.filter((r:any)=>r.status==="open")).toHaveLength(0);
    tomorrow();expect((await get()).schedule.at(-1)).toMatchObject({status:"open",date:"2026-11-01",priority:6});
  });
  it("keeps older app policy metadata intact",async()=>{
    const saved=await get();delete saved.projects[0].readingPolicy;
    const result=await coordinator(storage).fetch(request("/projects","PUT",saved));
    expect((await result.json<any>()).projects[0].readingPolicy).toBe(true);
  });
  it("rejects direct finished status writes and keeps stale session retries from changing the ledger",async()=>{
    expect((await patch({status:"finished"})).status).toBe(400);
    await patch({stop:"10:15",status:"in_progress"});
    const c=coordinator(storage);
    await c.fetch(request("/tasks/2/complete","POST",{stop:"10:30"}));
    expect((await get()).schedule[0].stop).toBe("10:15");
    await patch({finishBook:true},3);
    await c.fetch(request("/tasks/3/complete","POST",{stop:"11:00"}));
    expect(fixture.rows[1][11]).toBe("finished");
  });
  it("preserves live time when a later blank copy overlaps the current session",async()=>{
    const extra=book(day,"open");extra[9]="";fixture.rows.push(extra);
    expect((await get()).schedule[0].readingProgress).toMatchObject({loggedOnDateMinutes:15,liveRowId:"schedule:2"});
  });
  it("does not make a duplicate when the continuation append response is lost",async()=>{
    fixture.failAfterAppend=true; await patch({stop:"10:15",status:"in_progress"});
    await get();expect((await get()).schedule).toHaveLength(2);
  });
  it("keeps a zero remaining estimate active until explicit finish",async()=>{
    await patch({readingMinutesLeft:0}); await patch({stop:"10:15",status:"done"});
    expect((await get()).schedule).toHaveLength(1);
    tomorrow();
    expect((await get()).schedule[1]).toMatchObject({taskId:"book",estimateMinutes:15,status:"open"});
  });
  it("keeps finished state on stale start and completion patches",async()=>{
    await patch({finishBook:true});
    expect((await patch({status:"in_progress",start:"11:30",stop:null})).ok).toBe(false);
    expect(fixture.rows[0][11]).toBe("finished");
    expect((await patch({readingMinutesLeft:120})).ok).toBe(false);
  });
  it("archives yesterday’s blank continuation when creating the new daily row",async()=>{
    await patch({stop:"10:15",status:"logged"}); tomorrow();
    const {schedule}=await get();
    expect(schedule.at(-1)).toMatchObject({priority:6,estimateMinutes:360,date:"2026-11-01"});
    expect(schedule.filter((r:any)=>r.status==="open")).toHaveLength(1);
  });
});