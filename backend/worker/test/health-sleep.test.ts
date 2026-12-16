import { describe, expect, it, vi } from "vitest";
import { handleHealthSleep } from "../src/health-sleep";
import type { HealthSleepEntry } from "../src/health-sleep";
import { NudgeCoordinator } from "../src/nudges";
import { ProjectCoordinator } from "../src/projects";
import worker from "../src/index";
import * as sheets from "../src/sheets";
import type { Env, TrackerSnapshot } from "../src/types";

function memoryStorage() {
  const values = new Map<string, unknown>();
  type MemoryStorage = {
    get<T>(key: string): Promise<T | undefined>;
    put(key: string, value: unknown): Promise<void>;
    transaction<T>(operation: (transaction: MemoryStorage) => Promise<T>): Promise<T>;
  };
  const storage: MemoryStorage = {
    async get<T>(key: string) { return values.get(key) as T | undefined; },
    async put(key: string, value: unknown) { values.set(key, structuredClone(value)); },
    async transaction<T>(operation: (transaction: MemoryStorage) => Promise<T>): Promise<T> { return operation(storage); }
  };
  return storage as unknown as DurableObjectStorage;
}

const sleep: HealthSleepEntry = {
  date: "2026-10-27", source: "healthkit", syncedAt: "2026-10-27T08:00:00Z",
  intervals: [{ id: "night", start: "2026-10-26T22:00:00Z", end: "2026-10-27T06:00:00Z" }],
  phases: [
    { id: "deep", phase: "deep", start: "2026-10-26T22:00:00Z", end: "2026-10-27T01:00:00Z" },
    { id: "rem", phase: "rem", start: "2026-10-27T05:00:00Z", end: "2026-10-27T06:00:00Z" }
  ]
};
function put(value: unknown = sleep) {
  return new Request("https://nudge/health-sleep", { method: "PUT", body: JSON.stringify(value) });
}

describe("Health sleep storage", () => {
  it("round-trips overnight intervals and stages and keeps dates separate", async () => {
    const storage = memoryStorage();
    expect((await handleHealthSleep(put(), storage)).status).toBe(200);
    const current = await handleHealthSleep(new Request("https://nudge/health-sleep?date=2026-10-27"), storage);
    expect(await current.json()).toEqual({ sleep });
    const other = await handleHealthSleep(new Request("https://nudge/health-sleep?date=2026-10-26"), storage);
    expect(await other.json()).toEqual({ sleep: null });
  });

  it("does not replace newer sleep when an older offline upload arrives", async () => {
    const storage = memoryStorage();
    await handleHealthSleep(put(), storage);
    const older = { ...sleep, syncedAt: "2026-10-27T07:00:00Z", phases: [] };
    expect(await (await handleHealthSleep(put(older), storage)).json()).toEqual(sleep);
  });

  it.each([
    { ...sleep, date: "2026-02-30" },
    { ...sleep, intervals: [] },
    { ...sleep, intervals: [{ id: "bad", start: "2026-10-27T06:00:00Z", end: "2026-10-26T22:00:00Z" }] },
    { ...sleep, phases: [{ ...sleep.phases![0], phase: "unknown" }] },
    { ...sleep, phases: [{ id: "missing-phase", start: "2026-10-27T05:00:00Z", end: "2026-10-27T06:00:00Z" }] },
    { ...sleep, syncedAt: "invalid" }
  ])("rejects malformed data without replacing a valid record", async invalid => {
    const storage = memoryStorage();
    await handleHealthSleep(put(), storage);
    expect((await handleHealthSleep(put(invalid), storage)).status).toBe(400);
    const current = await handleHealthSleep(new Request("https://nudge/health-sleep?date=2026-10-27"), storage);
    expect(await current.json()).toEqual({ sleep });
  });

  it("keeps a legacy score when a later Health import has no score", async () => {
    const storage = memoryStorage();
    await handleHealthSleep(put({ ...sleep, appleSleepScore: 94 }), storage);
    const update = { ...sleep, syncedAt: "2026-10-27T09:00:00Z", phases: [] };
    expect(await (await handleHealthSleep(put(update), storage)).json()).toEqual({ ...update, appleSleepScore: 94 });
  });

  it("rejects unsupported methods and invalid dates", async () => {
    const storage = memoryStorage();
    expect((await handleHealthSleep(new Request("https://nudge/health-sleep", { method: "DELETE" }), storage)).status).toBe(405);
    expect((await handleHealthSleep(new Request("https://nudge/health-sleep?date=bad"), storage)).status).toBe(400);
  });
});

describe("cross-device Health sleep", () => {
  function environment() {
    const storage = memoryStorage();
    const env = { APP_API_TOKEN: "test-token", ADDON_API_TOKEN: "addon-token" } as Env;
    const coordinator = new NudgeCoordinator({ storage } as DurableObjectState, env);
    env.NUDGE_COORDINATOR = {
      idFromName: () => ({}), get: () => ({ fetch: (request: Request) => coordinator.fetch(request) })
    } as unknown as DurableObjectNamespace;
    const projects = new ProjectCoordinator({ storage: memoryStorage(), blockConcurrencyWhile: async (f: () => Promise<Response>) => f() } as unknown as DurableObjectState, env);
    env.PROJECT_COORDINATOR = {
      idFromName: () => ({}), get: () => ({ fetch: (request: Request) => projects.fetch(request) })
    } as unknown as DurableObjectNamespace;
    return env;
  }

  it.each(["GET", "PUT", "PATCH"])("requires the app token for %s, including reads", async method => {
    for (const token of [undefined, "addon-token"]) {
      const request = new Request("https://tracker/health/sleep?date=2026-10-27", {
        method, headers: token ? { Authorization: `Bearer ${token}` } : {},
        body: method === "PUT" ? JSON.stringify(sleep) : undefined
      });
      expect((await worker.fetch(request, environment())).status).toBe(401);
    }
  });

  it("returns the iPhone upload in a Mac snapshot without changing manual sleep", async () => {
    const snapshot: TrackerSnapshot = {
      serverTime: "2026-10-27T09:00:00Z", date: sleep.date,
      schedule: [], openTasks: [], caffeine: [], caffeineOptions: [], food: [], freeTime: [],
      sleep: { date: sleep.date, alarmTime: "07:30", plannedWake: "08:00" }
    };
    const read = vi.spyOn(sheets, "readSnapshot").mockResolvedValue(snapshot);
    try {
      const env = environment();
      const upload = await worker.fetch(new Request("https://tracker/health/sleep", {
        method: "PUT", headers: { Authorization: "Bearer test-token" }, body: JSON.stringify(sleep)
      }), env);
      expect(upload.status).toBe(200);
      const response = await worker.fetch(new Request(`https://tracker/snapshot?date=${sleep.date}`, {
        headers: { Authorization: "Bearer test-token" }
      }), env);
      expect(await response.json()).toEqual({ ...snapshot, healthSleep: sleep });
      // A Day Score edit round-trips with the same sample timestamp and intervals.
      const scored = { ...sleep, appleSleepScore: 92 };
      const scoreUpdate = await worker.fetch(new Request("https://tracker/health/sleep", {
        method: "PUT", headers: { Authorization: "Bearer test-token" }, body: JSON.stringify(scored)
      }), env);
      expect(await scoreUpdate.json()).toEqual(scored);
      const refreshed = await worker.fetch(new Request(`https://tracker/snapshot?date=${sleep.date}`, {
        headers: { Authorization: "Bearer test-token" }
      }), env);
      expect(await refreshed.json()).toEqual({ ...snapshot, healthSleep: scored });
      expect(snapshot.sleep).toEqual({ date: sleep.date, alarmTime: "07:30", plannedWake: "08:00" });
    } finally { read.mockRestore(); }
  });

  it("syncs scores independently, fills gaps only and never creates sleep intervals", async () => {
    const env = environment();
    const headers = { Authorization: "Bearer test-token" };
    const patch = (appleSleepScore: unknown, onlyIfMissing = false) => worker.fetch(new Request("https://tracker/health/sleep", {
      method:"PATCH", headers, body:JSON.stringify({date:sleep.date, appleSleepScore, onlyIfMissing})
    }), env);
    const read = vi.spyOn(sheets,"readSnapshot").mockResolvedValue({date:sleep.date, sleep:null} as TrackerSnapshot);
    const snapshot = async () => (await worker.fetch(new Request("https://tracker/snapshot?date=" + sleep.date, {headers}),env)).json();
    try {
      for (const bad of [101, -1, 0.1, "95", undefined]) expect((await patch(bad)).status).toBe(400);
      expect(await (await patch(95, true)).json()).toEqual({date:sleep.date, appleSleepScore:95});
      expect(await snapshot()).toMatchObject({healthSleep:null, sleep:null, appleSleepScore:95});
      expect(await (await patch(80,true)).json()).toMatchObject({appleSleepScore:95});
      await worker.fetch(new Request("https://tracker/health/sleep", {
        method:"PUT", headers, body:JSON.stringify({...sleep,appleSleepScore:80})
      }),env);
      expect(await snapshot()).toEqual({date:sleep.date,sleep:null,healthSleep:{...sleep,appleSleepScore:95}});
      await patch(0);
      expect(await snapshot()).toMatchObject({healthSleep:{...sleep,appleSleepScore:0}});
      await patch(null);
      expect(await (await patch(98,true)).json()).toMatchObject({appleSleepScore:null});
      expect(await snapshot()).toEqual({date:sleep.date,sleep:null,healthSleep:sleep});
    } finally { read.mockRestore(); }
  });

  it("keeps ordinary dashboard data available during a sleep-storage outage", async () => {
    const snapshot: TrackerSnapshot = { serverTime: "2026-10-27T09:00:00Z", date: sleep.date,
      schedule: [], openTasks: [], caffeine: [], caffeineOptions: [], food: [], freeTime: [], sleep: null };
    const read = vi.spyOn(sheets, "readSnapshot").mockResolvedValue(snapshot);
    try {
      const env = environment();
      env.NUDGE_COORDINATOR = { idFromName: () => ({}), get: () => ({ fetch: async () => { throw new Error("Unavailable"); } }) } as unknown as DurableObjectNamespace;
      const response = await worker.fetch(new Request(`https://tracker/snapshot?date=${sleep.date}`, {
        headers: { Authorization: "Bearer test-token" }
      }), env);
      expect(response.status).toBe(200);
      expect(await response.json()).toMatchObject({ ...snapshot, healthSleepError: expect.any(String) });
    } finally { read.mockRestore(); }
  });
});
