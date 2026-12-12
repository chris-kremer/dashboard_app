import { beforeEach, describe, expect, it, vi } from "vitest";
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
        const row = Number(update.range.match(/U(\d+)/)![1]);
        fixture.rows[row - 2][20] = update.values[0][0]; fixture.writes++;
      }
    },
    appendTask: async (env: unknown, body: any) => {
      const row = Array(21).fill(""); row[0] = body.date; row[1] = body.task; row[2] = body.category; row[4] = body.priority; row[5] = body.estimateMinutes; row[20] = body.taskId;
      fixture.rows.push(row); fixture.writes++;
      if (fixture.failAfterAppend) { fixture.failAfterAppend = false; throw new Error("Lost Sheet write response"); }
      return actual.parseSchedule([row], fixture.rows.length + 1)[0];
    },
    completeTask: async (env: unknown, rowNumber: number) => {
      fixture.rows[rowNumber - 2][11] = "done";
      return actual.parseSchedule([fixture.rows[rowNumber - 2]], rowNumber)[0];
    },
    patchTask: async (env: unknown, rowNumber: number, body: any) => {
      if (body.status) fixture.rows[rowNumber - 2][11] = body.status;
      if (body.task) fixture.rows[rowNumber - 2][1] = body.task;
      return actual.parseSchedule([fixture.rows[rowNumber - 2]], rowNumber)[0];
    }
  };
});

function coordinator(storage = new Map<string, unknown>()) {
  let queue = Promise.resolve();
  return new ProjectCoordinator({
    storage: { get: async (k: string) => structuredClone(storage.get(k)), put: async (k: string, v: unknown) => { storage.set(k, structuredClone(v)); } },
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


describe("reading reminder cycles", () => {
  beforeEach(() => { fixture.rows=[]; fixture.writes=0; fixture.failAfterAppend=false; vi.stubGlobal("fetch",vi.fn(async()=>Response.json({values:fixture.rows}))); });
  const config=()=>({revision:0,projects:[{id:"reading",name:"Reading",category:"Personal",closed:false,readingPolicy:true,completionTask:{title:"Look for your next book",estimateMinutes:20,priority:2}}],groups:[],memberships:[{taskId:"book",projectId:"reading"}]});
  const book=(id="book",estimate=59)=>{const r=Array(21).fill("");r[0]="2999-01-01";r[1]="Title (Author)";r[5]=estimate;r[20]=id;return r;};
  it("creates one reminder, retains it across restarts and completion, and rearms for a new book",async()=>{
    fixture.rows=[book()]; const storage=new Map<string,unknown>();let c=coordinator(storage);
    expect((await c.fetch(request("/projects","PUT",config()))).status).toBe(200); expect(fixture.rows).toHaveLength(2);
    await c.fetch(request("/projects")); c=coordinator(storage); await c.fetch(request("/projects"));expect(fixture.rows).toHaveLength(2);
    await c.fetch(request("/tasks/3/complete","POST",{}));await c.fetch(request("/projects"));expect(fixture.rows).toHaveLength(2);
    fixture.rows[0][11]="done";await c.fetch(request("/projects"));expect(fixture.rows).toHaveLength(2);
    fixture.rows.push(book("new",120));const saved:any=await(await c.fetch(request("/projects"))).json();
    saved.memberships.push({taskId:"new",projectId:"reading"});expect((await c.fetch(request("/projects","PUT",saved))).status).toBe(200);expect(fixture.rows).toHaveLength(3);
    fixture.rows[2][5]=30;await c.fetch(request("/projects"));expect(fixture.rows).toHaveLength(4);
  });
  it("preserves the policy when an older app saves metadata",async()=>{
    fixture.rows=[book("book",120)]; const c=coordinator();const saved:any=await(await c.fetch(request("/projects","PUT",config()))).json();
    delete saved.projects[0].readingPolicy; const result:any=await(await c.fetch(request("/projects","PUT",saved))).json();expect(result.projects[0].readingPolicy).toBe(true);
  });
  it("recovers the same reminder after a lost append response",async()=>{
    fixture.rows=[book()];const storage=new Map<string,unknown>();const c=coordinator(storage);fixture.failAfterAppend=true;
    await c.fetch(request("/projects","PUT",config()));expect(fixture.rows).toHaveLength(2);
    await coordinator(storage).fetch(request("/projects"));await coordinator(storage).fetch(request("/projects"));expect(fixture.rows).toHaveLength(2);
  });
});
