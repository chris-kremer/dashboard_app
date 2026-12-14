import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { DayPlanCoordinator, startsFor } from "../src/day-plans";
import worker from "../src/index";
import * as nudges from "../src/nudges";
import * as projects from "../src/projects";
import type { Env, ScheduleItem } from "../src/types";

const date = "2030-01-15";
const at = (hours: string) => Date.parse(date + "T" + hours + ":00+01:00");
const task = { id: "00000000-0000-0000-0000-000000000001", kind: "task", title: "Test", sourceKey: "task:t",
  start: 600, duration: 30 };
const plan = { date, revision: 0, blocks: [task] };
const phone = { token: "a".repeat(64), environment: "production", alerts: true };

function fixture() {
  const values = new Map<string, unknown>();
  let alarm: number | undefined;
  const storage = {
    get: async (key: string) => structuredClone(values.get(key)),
    put: async (key: string, value: unknown) => values.set(key, structuredClone(value)),
    delete: async (key: string) => values.delete(key),
    list: async ({ prefix, start = "", limit }: { prefix: string; start?: string; limit?: number }) =>
      new Map([...values].sort().filter(([key]) => key.startsWith(prefix) && key >= start).slice(0, limit)),
    transaction: async (operation: (tx: unknown) => Promise<unknown>) => operation(storage),
    setAlarm: async (time: number) => { alarm = time; },
    deleteAlarm: async () => { alarm = undefined; }
  };
  const env = { APP_API_TOKEN: "test", APNS_KEY_ID: "mock", APNS_PRIVATE_KEY: "mock", APNS_TEAM_ID: "mock",
    APNS_TOPIC: "test", TIME_ZONE: "Europe/Berlin" } as Env;
  const jobs: Promise<void>[] = [];
  const server = new DayPlanCoordinator({ storage, waitUntil: (p: Promise<void>) => jobs.push(p) } as unknown as DurableObjectState, env);
  env.DAY_PLAN_COORDINATOR = { idFromName: () => "primary", get: () => server } as unknown as DurableObjectNamespace;
  const request = async (path: string, body?: unknown, auth = true) => {
    const response = await worker.fetch(new Request("https://example.invalid/plans" + path, {
      method: body ? "PUT" : "GET", headers: auth ? { authorization: "Bearer test" } : {},
      body: JSON.stringify(body)
    }), env);
    await Promise.all(jobs);
    return response;
  };
  const send = vi.spyOn(nudges, "sendAPNs").mockResolvedValue({ ok: true, status: 200 });
  const schedule = vi.spyOn(projects, "readProjectSchedule").mockResolvedValue([]);
  return { request, send, schedule, server, next: () => alarm };
}

describe("connected day plans", () => {
  beforeEach(() => { vi.useFakeTimers(); vi.setSystemTime(at("09:00")); });
  afterEach(() => { vi.restoreAllMocks(); vi.useRealTimers(); });

  it("requires the app credential, validates days, task IDs and bounds", async () => {
    const { request } = fixture();
    expect((await request("?from=" + date, undefined, false)).status).toBe(401);
    expect((await request("/device", phone, false)).status).toBe(401);
    expect((await request("/" + date, plan, false)).status).toBe(401);
    expect((await request("?from=2030-02-30")).status).toBe(400);
    for (const blocks of [[task, task], [{ ...task, start: 1440 }], [{ ...task, duration: 0 }],
      [{ ...task, kind: "other" }], [{ ...task, sourceKey: undefined }]]) {
      expect((await request("/" + date, { ...plan, blocks })).status).toBe(400);
    }
    expect((await request("/device", { ...phone, alerts: "false" })).status).toBe(400);
  });

  it("round-trips edits and clears, keeps retries idempotent and rejects stale writes", async () => {
    const { request, next, send } = fixture();
    await request("/device", phone);
    const first = { ...plan, revision: 1 };
    expect(await (await request("/" + date, plan)).json()).toEqual(first);
    expect(await (await request("/" + date, plan)).json()).toEqual(first);
    expect(send).toHaveBeenCalledTimes(1);
    expect(send.mock.calls[0][2]).toEqual({ aps: { "content-available": 1 }, kind: "plan_sync" });
    expect(next()).toBe(at("10:00"));
    const moved = { ...first, blocks: [{ ...task, start: 720 }] };
    expect((await request("/" + date, moved)).status).toBe(200);
    expect(next()).toBe(at("12:00"));
    expect((await request("/" + date, first)).status).toBe(409);
    expect(await (await request("?date=" + date)).json()).toEqual({ plans: [{ ...moved, revision: 2 }] });
    await request("/" + date, { ...plan, revision: 2, blocks: [] });
    expect(next()).toBeUndefined();
    expect((await request("/" + date, plan)).status).toBe(409);
    expect(await (await request("?from=" + date)).json()).toEqual({ plans: [{ date, revision: 3, blocks: [] }] });
    expect(await (await request("?from=2030-01-16")).json()).toEqual({ plans: [] });
  });

  it("sends a single deep-linked alert to enabled phones and advances to tomorrow", async () => {
    const { request, server, send, next } = fixture();
    await request("/device", phone);
    await request("/device", { ...phone, token: "b".repeat(64), alerts: false });
    await request("/" + date, { ...plan, blocks: [task, { ...task, id: task.id.slice(0,-1)+"2", kind: "calendar", start: 590 }] });
    await request("/2030-01-16", { ...plan, date: "2030-01-16" });
    expect(next()).toBe(at("10:00"));
    send.mockClear();
    vi.setSystemTime(at("10:00"));
    await server.alarm();
    expect(send).toHaveBeenCalledTimes(1);
    expect(send.mock.calls[0][1].token).toBe(phone.token);
    expect(send.mock.calls[0][2]).toMatchObject({ kind: "plan_start", planDate: date, minute: 600 });
    expect(next()).toBe(at("10:00") + 86400_000);
    await request("/device", { ...phone, alerts: false });
    vi.setSystemTime(at("10:00") + 86400_000);
    await server.alarm();
    expect(send).toHaveBeenCalledTimes(1);
    expect(next()).toBeUndefined();
  });

  it.each(["in_progress", "done", "cancelled"])("skips a task with status %s", async status => {
    const { request, schedule, server, send } = fixture();
    await request("/device", phone);
    await request("/" + date, plan);
    schedule.mockResolvedValue([{ date, taskId: "t", status } as ScheduleItem]);
    vi.setSystemTime(at("10:00"));
    send.mockClear();
    await server.alarm();
    expect(send).not.toHaveBeenCalled();
  });

  it("does not deliver the old start when a save arrives during the schedule read", async () => {
    const { request, schedule, server, send, next } = fixture();
    await request("/device", phone);
    await request("/" + date, plan);
    vi.setSystemTime(at("10:00"));
    schedule.mockImplementationOnce(async () => {
      await request("/" + date, { ...plan, revision: 1, blocks: [{ ...task, start: 720 }] });
      return [];
    });
    await server.alarm();
    expect(send.mock.calls.filter(call => call[3] === "alert")).toHaveLength(0);
    expect(next()).toBe(at("12:00"));
  });

  it("skips expired alerts and does not read Sheets for accounts without alert recipients", async () => {
    const { request, schedule, server, send, next } = fixture();
    await request("/" + date, plan);
    vi.setSystemTime(at("10:00"));
    await server.alarm();
    expect(schedule).not.toHaveBeenCalled();
    await request("/device", phone);
    await request("/" + date, { ...plan, revision: 1, blocks: [{ ...task, start: 720 }] });
    send.mockClear();
    vi.setSystemTime(at("12:06"));
    await server.alarm();
    expect(send).not.toHaveBeenCalled();
    expect(next()).toBeUndefined();
  });

  it("retries a transient failure only for the affected phone", async () => {
    const { request, server, send, next } = fixture();
    await request("/device", phone);
    await request("/device", { ...phone, token: "b".repeat(64) });
    await request("/" + date, plan);
    vi.setSystemTime(at("10:00"));
    send.mockClear().mockResolvedValueOnce({ ok: false, status: 503 });
    await server.alarm();
    expect(next()).toBe(at("10:00") + 30_000);
    vi.setSystemTime(at("10:01"));
    await server.alarm();
    expect(next()).toBeUndefined();
    expect(send.mock.calls.map(c => c[1].token[0])).toEqual(["a", "b", "a"]);
  });

  it("handles skipped and repeated wall times and summer offsets", () => {
    const times = (day: string) => startsFor({ ...plan, date: day, blocks: [{ ...task, start: 150 }] }, "Europe/Berlin", 0);
    expect(times("2026-03-29")).toEqual([]);
    expect(times("2026-10-25")[0].at).toBe(Date.parse("2026-10-25T00:30Z"));
    expect(times("2026-07-12")[0].at).toBe(Date.parse("2026-07-12T00:30Z"));
  });
});
