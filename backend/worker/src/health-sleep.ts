// Health sleep is stored separately from manually entered sleep and project data.
export interface HealthSleepEntry {
  date: string;
  source: "healthkit";
  syncedAt: string;
  appleSleepScore?: number;
  intervals: Array<{ id: string; start: string; end: string }>;
  phases?: Array<{ id: string; phase: string; start: string; end: string }>;
}

export function validSleepDate(value: string): boolean {
  return /^\d{4}-\d{2}-\d{2}$/.test(value)
    && Number.isFinite(Date.parse(value))
    && new Date(value).toISOString().slice(0, 10) === value;
}

function validScore(value: unknown): value is number {
  return typeof value === "number" && Number.isInteger(value) && value >= 0 && value <= 100;
}

// A score edit is independent of sample timestamps. Explicit clears also
// prevent another device's legacy backfill from resurrecting an old value.
type ScoreEdit = { appleSleepScore: number | null };
function withScore(sleep: HealthSleepEntry, edit?: ScoreEdit): HealthSleepEntry {
  if (!edit) return sleep;
  const result = { ...sleep };
  if (edit.appleSleepScore === null) delete result.appleSleepScore;
  else result.appleSleepScore = edit.appleSleepScore;
  return result;
}

function validEntry(value: unknown): value is HealthSleepEntry {
  if (!value || typeof value !== "object") return false;
  const entry = value as HealthSleepEntry;
  if (!validSleepDate(entry.date) || entry.source !== "healthkit"
    || (entry.appleSleepScore !== undefined && !validScore(entry.appleSleepScore))
    || !validTimestamp(entry.syncedAt)
    || !Array.isArray(entry.intervals) || entry.intervals.length === 0 || entry.intervals.length > 1000
    || (entry.phases !== undefined && (!Array.isArray(entry.phases) || entry.phases.length > 5000))) return false;
  const phases = new Set(["inBed", "awake", "asleepUnspecified", "core", "deep", "rem"]);
  return entry.intervals.every(interval => validInterval(interval))
    && (entry.phases ?? []).every(interval => validInterval(interval) && phases.has(interval.phase));

  function validInterval(interval: HealthSleepEntry["intervals"][number]): boolean {
    if (!interval || typeof interval !== "object" || typeof interval.id !== "string"
      || interval.id.length === 0 || interval.id.length > 65536
      || !validTimestamp(interval.start) || !validTimestamp(interval.end)) return false;
    const start = Date.parse(interval.start), end = Date.parse(interval.end);
    return end > start
      && end - start <= 48 * 3600_000
      && Math.abs(end - Date.parse(entry.date)) <= 3 * 86400_000;
  }
}

function validTimestamp(value: string): boolean {
  return typeof value === "string" && /^\d{4}-\d{2}-\d{2}T/.test(value)
    && /(Z|[+-]\d{2}:\d{2})$/.test(value) && Number.isFinite(Date.parse(value));
}

export async function handleHealthSleep(request: Request, storage: DurableObjectStorage): Promise<Response> {
  const json = (value: unknown, status = 200) => Response.json(value, { status });
  if (request.method === "GET") {
    const date = new URL(request.url).searchParams.get("date") ?? "";
    if (!validSleepDate(date)) return json({ error: "invalid_date" }, 400);
    const [sleep, edit] = await Promise.all([
      storage.get<HealthSleepEntry>(`health-sleep:${date}`),
      storage.get<ScoreEdit>(`sleep-score:${date}`)
    ]);
    if (sleep) return json({ sleep: withScore(sleep, edit) });
    return json({ sleep: null, appleSleepScore: edit?.appleSleepScore ?? undefined });
  }
  if (request.method === "PATCH") {
    const body = await request.json<Record<string, unknown>>().catch(() => null);
    if (!body || typeof body.date !== "string" || !validSleepDate(body.date) ||
        (body.appleSleepScore !== null && !validScore(body.appleSleepScore)) ||
        typeof body.onlyIfMissing !== "boolean" || (body.onlyIfMissing && body.appleSleepScore === null)) {
      return json({ error: "invalid_sleep_score" }, 400);
    }
    const { date, appleSleepScore, onlyIfMissing } = body;
    const saved = await storage.transaction(async tx => {
      const key = `sleep-score:${date}`;
      if (onlyIfMissing) {
        const previous = await tx.get<ScoreEdit>(key);
        if (previous) return previous;
        const legacy = await tx.get<HealthSleepEntry>(`health-sleep:${date}`);
        if (legacy?.appleSleepScore !== undefined) return { appleSleepScore: legacy.appleSleepScore };
      }
      const edit = { appleSleepScore };
      await tx.put(key, edit);
      return edit;
    });
    return json({ date, ...saved });
  }
  if (request.method !== "PUT") return json({ error: "method_not_allowed" }, 405);
  const text = await request.text();
  if (text.length > 1_000_000) return json({ error: "sleep_payload_too_large" }, 413);
  let entry: unknown;
  try { entry = JSON.parse(text); } catch { return json({ error: "invalid_sleep" }, 400); }
  if (!validEntry(entry)) return json({ error: "invalid_sleep" }, 400);
  const sleep = entry;
  // A delayed retry must not overwrite a more recent Health import.
  const saved = await storage.transaction(async transaction => {
    const current = await transaction.get<HealthSleepEntry>(`health-sleep:${sleep.date}`);
    const edit = await transaction.get<ScoreEdit>(`sleep-score:${sleep.date}`);
    if (current && Date.parse(current.syncedAt) > Date.parse(sleep.syncedAt)) return withScore(current, edit);
    // Preserve scores from pre-PATCH clients across later Health imports.
    // Older editors submit a full record with the original sample timestamp.
    const next = { ...sleep };
    if (current && Date.parse(current.syncedAt) < Date.parse(sleep.syncedAt)) {
      if (current.appleSleepScore !== undefined) next.appleSleepScore = current.appleSleepScore;
      else delete next.appleSleepScore;
    }
    if (edit) delete next.appleSleepScore;
    await transaction.put(`health-sleep:${sleep.date}`, next);
    return withScore(next, edit);
  });
  return json(saved);
}
