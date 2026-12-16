import { validSleepDate } from "./health-sleep";
import { hasAPNsConfiguration, sendAPNs, type DeviceRegistration } from "./nudges";
import { readProjectSchedule } from "./projects";
import type { Env, ScheduleItem } from "./types";

interface Block {
  id: string;
  kind: string;
  title: string;
  start: number;
  duration: number;
  sourceKey?: string;
}
interface Plan { date: string; revision: number; blocks: Block[] }
interface Phone extends DeviceRegistration { alerts: boolean }
interface Start { at: number; id: string; sent?: string[] }
interface Queue { revision: number; starts: Start[] }

const kinds = new Set(["task", "calendar", "breakfast", "lunch", "dinner", "personal", "rest", "custom"]);
const grace = 5 * 60_000;
const json = (body: unknown, status = 200) =>
  Response.json(body, { status, headers: { "Cache-Control": "private, no-store" } });

function valid(plan: Plan, date: string): boolean {
  if (!plan || !validSleepDate(date) || plan.date !== date || !Number.isSafeInteger(plan.revision) ||
      plan.revision < 0 || !Array.isArray(plan.blocks) || plan.blocks.length > 512) return false;
  const ids = new Set<string>(), tasks = new Set<string>();
  for (const b of plan.blocks) {
    if (!b || typeof b.id !== "string" || !/^[a-f0-9]{8}(-[a-f0-9]{4}){3}-[a-f0-9]{12}$/i.test(b.id) ||
        ids.has(b.id.toLowerCase()) || !kinds.has(b.kind) || typeof b.title !== "string" ||
        !b.title.trim() || b.title.length > 2000 || !Number.isInteger(b.start) || b.start < 0 ||
        !Number.isInteger(b.duration) || b.duration < 1 || b.start + b.duration > 1440 ||
        (b.sourceKey != null && (typeof b.sourceKey !== "string" || b.sourceKey.length > 2048))) return false;
    ids.add(b.id.toLowerCase());
    if (b.kind === "task") {
      if (!b.sourceKey || !/^(task|row):.+/.test(b.sourceKey) || tasks.has(b.sourceKey)) return false;
      tasks.add(b.sourceKey);
    }
  }
  return new TextEncoder().encode(JSON.stringify(plan)).length <= 120_000;
}

// Convert local wall times using the offsets on both sides of the day.
// On a clock change, use the first occurrence and skip nonexistent times.
export function startsFor(plan: Plan, zone: string, now: number): Start[] {
  const utc = Date.parse(plan.date);
  if (utc + 48 * 3600_000 < now) return [];
  const clock = new Intl.DateTimeFormat("en-GB", { timeZone: zone, year: "numeric", month: "2-digit",
    day: "2-digit", hour: "2-digit", minute: "2-digit", hourCycle: "h23" });
  function wall(at: number) {
    const p = Object.fromEntries(clock.formatToParts(at).map(x => [x.type, Number(x.value)]));
    return Date.UTC(p.year, p.month - 1, p.day, p.hour, p.minute);
  }
  const offsets = new Set([-18, 12, 42].map(hours => utc + hours * 3600_000).map(at => wall(at) - at));
  const starts: Start[] = [];
  for (const b of plan.blocks) {
    if (b.kind !== "task") continue;
    const target = utc + b.start * 60_000;
    const at = Math.min(...Array.from(offsets, offset => target - offset).filter(t => wall(t) === target));
    if (Number.isFinite(at) && at > now) starts.push({ at, id: b.id });
  }
  return starts.sort((a, b) => a.at - b.at);
}

function suppressed(rows: ScheduleItem[], block: Block, date: string) {
  const matches = rows.filter(r => r.date <= date && (block.sourceKey === "row:" + r.rowId ||
    (r.source === "work_ahead" && block.sourceKey === "row:" + r.sourceId?.slice(11)) ||
    (r.taskId && block.sourceKey === "task:" + r.taskId.trim())));
  const latest = matches.sort((a, b) => b.date.localeCompare(a.date) || b.rowNumber - a.rowNumber)[0];
  if (latest?.move) return true;
  return latest && (latest.status === "done" || latest.status === "cancelled" ||
    (latest.date === date && latest.status === "in_progress" && !latest.stop));
}

const clock = (minute: number) =>
  [Math.floor(minute / 60), minute % 60].map(n => String(n).padStart(2, "0")).join(":");

// The app's bearer-authenticated account has one plan per date. Keep the
// reminder alarm separate from the media coordinator's independent alarm.
export class DayPlanCoordinator {
  constructor(private state: DurableObjectState, private env: Env) {}

  async fetch(request: Request): Promise<Response> {
    const url = new URL(request.url);
    const db = this.state.storage;
    if (request.method === "GET" && url.pathname === "/plans") {
      const date = url.searchParams.get("date");
      const from = date ?? url.searchParams.get("from") ?? "";
      if (!validSleepDate(from)) return json({ error: "invalid_date" }, 400);
      if (date) {
        const plan = await db.get<Plan>("plan:" + date);
        return json({ plans: plan ? [plan] : [] });
      }
      const plans = await db.list<Plan>({ prefix: "plan:", start: "plan:" + from });
      return json({ plans: [...plans.values()] });
    }
    if (request.method !== "PUT") return json({ error: "method_not_allowed" }, 405);
    if (url.pathname === "/plans/device") {
      const body = await request.json<Phone>().catch(() => null);
      if (!body || typeof body.token !== "string" || !/^[a-f0-9]{32,512}$/.test(body.token) ||
          !["production", "sandbox"].includes(body.environment) || typeof body.alerts !== "boolean") {
        return json({ error: "invalid_device" }, 400);
      }
      await db.transaction(async tx => {
        const devices = await tx.get<Phone[]>("phones") ?? [];
        const next = devices.filter(d => d.token !== body.token);
        next.push({ token: body.token, environment: body.environment, alerts: body.alerts, updatedAt: Date.now() });
        await tx.put("phones", next.slice(-8));
      });
      return json({ enabled: body.alerts && hasAPNsConfiguration(this.env) });
    }
    const date = url.pathname.slice("/plans/".length);
    const input = await request.json<Plan>().catch(() => null);
    if (!input || !valid(input, date)) return json({ error: "invalid_plan" }, 400);
    const blocks = input.blocks.map(({ id, kind, title, start, duration, sourceKey }) =>
      ({ id, kind, title, start, duration, ...(sourceKey == null ? {} : { sourceKey }) }));
    const result = await db.transaction(async tx => {
      const current = await tx.get<Plan>("plan:" + date);
      if (current && JSON.stringify(current.blocks) === JSON.stringify(blocks)) {
        return { plan: current, changed: false };
      }
      if ((current?.revision ?? 0) !== input.revision) return null;
      const plan = { date, revision: input.revision + 1, blocks };
      const starts = startsFor(plan, this.env.TIME_ZONE ?? "Europe/Berlin", Date.now());
      // An empty plan is a versioned deletion, so offline clients cannot revive it.
      await tx.put("plan:" + date, plan);
      await this.schedule(tx, date, { revision: plan.revision, starts });
      return { plan, changed: true };
    });
    if (!result) return json({ error: "plan_changed" }, 409);
    if (result.changed) this.state.waitUntil(this.notifyPhones());
    return json(result.plan);
  }

  private async schedule(tx: DurableObjectTransaction, date: string, queue: Queue) {
    if (queue.starts.length) await tx.put("queue:" + date, queue);
    else await tx.delete("queue:" + date);
    const next = await tx.list<Queue>({ prefix: "queue:", limit: 1 });
    const first = [...next.values()][0]?.starts[0];
    if (first) await tx.setAlarm(first.at);
    else await tx.deleteAlarm();
  }

  private async notifyPhones() {
    if (!hasAPNsConfiguration(this.env)) return;
    const phones = await this.state.storage.get<Phone[]>("phones") ?? [];
    await Promise.allSettled(phones.map(phone => sendAPNs(this.env, phone,
      { aps: { "content-available": 1 }, kind: "plan_sync" }, "background",
      { collapse: "plan-sync", expires: Date.now() + 3600_000 })));
  }

  async alarm() {
    const db = this.state.storage;
    const [item] = await db.list<Queue>({ prefix: "queue:", limit: 1 });
    if (!item) return;
    const [key, queue] = item;
    const date = key.slice("queue:".length);
    const now = Date.now();
    const due = queue.starts.filter(s => s.at <= now && now < s.at + grace);
    const remaining = queue.starts.filter(s => s.at > now);
    const plan = await db.get<Plan>("plan:" + date);
    if (!plan || plan.revision !== queue.revision) return;
    if (due.length && hasAPNsConfiguration(this.env) &&
        (await db.get<Phone[]>("phones"))?.some(phone => phone.alerts)) {
      // A slow Sheets read must not undo an intervening move, clear or opt-out.
      // Keep the scheduled start if task status is temporarily unavailable.
      const rows = await readProjectSchedule(this.env).catch(() => []);
      const phones = (await db.get<Phone[]>("phones") ?? []).filter(phone => phone.alerts);
      for (const start of due) {
        const block = plan.blocks.find(b => b.id === start.id);
        if (!block || suppressed(rows, block, date)) continue;
        const sent = new Set(start.sent);
        let retry = false;
        for (const phone of phones) {
          if (sent.has(phone.token) || Date.now() >= start.at + grace) continue;
          if ((await db.get<Plan>("plan:" + date))?.revision !== plan.revision) return;
          const body = block.title.slice(0, 300) + " · " + clock(block.start) + "–" + clock(block.start + block.duration);
          try {
            const result = await sendAPNs(this.env, phone, {
              aps: { alert: { title: "Time to start", body }, sound: "default" },
              kind: "plan_start", planDate: date, minute: block.start
            }, "alert", { collapse: "plan-" + block.id, expires: start.at + grace });
            if (result.ok) sent.add(phone.token);
            else if (result.status === 429 || result.status >= 500) retry = true;
          } catch { retry = true; }
        }
        if (retry) remaining.push({ ...start, sent: [...sent] });
      }
    }
    await db.transaction(async tx => {
      if ((await tx.get<Queue>(key))?.revision !== plan.revision) return;
      await this.schedule(tx, date, { revision: plan.revision, starts: remaining.sort((a, b) => a.at - b.at) });
      if (remaining[0]?.at <= now) await tx.setAlarm(Math.min(now + 30_000, queue.starts.find(s => s.at > now)?.at ?? Infinity));
    });
  }
}
