import type { ScheduleItem } from './types';
import { validSleepDate } from './health-sleep';

// Match the activities emitted by HealthKitWorkoutStore, not arbitrary substrings.
// Unknown words stay significant: e.g. "buy walking shoes" is not a walk.
const names = [
  ['walk', 'walking', 'stroll', 'spaziergang', 'spazieren gehen', 'spazieren'],
  ['run', 'running', 'jog', 'jogging', 'laufen', 'joggen'],
  ['cycle', 'cycling', 'bike', 'biking', 'bike ride', 'bicycle ride', 'radfahren'],
  ['strength training', 'traditional strength training', 'weights', 'weight lifting', 'weightlifting', 'krafttraining'],
  ['functional strength training', 'functional strength'], ['core training', 'core workout', 'core'],
  ['swim', 'swimming', 'schwimmen'], ['hike', 'hiking', 'wandern'], ['row', 'rowing', 'rudern'],
  ['hiit', 'high intensity interval training'], ['soccer', 'football', 'fußball'],
  ['elliptical', 'cross trainer'], ['tennis'], ['basketball'], ['yoga']
];
const aliases = new Map(names.flatMap(group => group.map(name => [name, group[0]] as const)));
function activity(title: string) {
  const label = title.toLowerCase().normalize('NFKC')
    .replace(/\b\d+(?:[.,]\d+)?\s*(?:km|k|mi|miles?|mins?|minutes?)\b/g, ' ')
    .replace(/[^\p{L}\p{N}]+/gu, ' ')
    .replace(/\b(?:outdoors?|indoors?|morning|evening|afternoon|brisk|short|long|easy|go|for|a|an)\b/g, ' ')
    .trim().replace(/\s+/g, ' ');
  return aliases.get(label);
}
const sport = (row: ScheduleItem) => /^sports?$/i.test(row.category.trim());
const root = (id: string) => id.replace(/:segment:\d+$/, '');
const clock = /^(?:[01]\d|2[0-3]):[0-5]\d$/;

// Called inside the same serialized coordinator as the subsequent Sheets batch.
export function workoutImport(rows: ScheduleItem[], input: Pick<ScheduleItem, 'sourceId'|'task'|'status'|'date'|'start'|'stop'>):
  {existing?: ScheduleItem; plan?: ScheduleItem} {
  const {sourceId, date, start, stop, task} = input;
  if (typeof sourceId !== 'string' || !sourceId.trim() || typeof task !== 'string' ||
      input.status !== 'logged' || !validSleepDate(date) || !start || !stop || !clock.test(start) || !clock.test(stop)) {
    throw new Error('Invalid HealthKit workout');
  }
  const id = root(sourceId);
  const siblings = rows.filter(r => r.source === 'healthkit-workout' && r.sourceId && root(r.sourceId) === id);
  // Older clients sent a single UUID covering all segments.
  const existing = siblings.find(r => r.sourceId === sourceId || r.sourceId === id || sourceId === id);
  if (existing) return {existing};
  const kind = activity(task);
  if (!kind || start === stop) return {};
  const sameDay = rows.filter(r => r.date === date && sport(r) && activity(r.task) === kind);
  const duplicate = sameDay.find(r => (r.status === 'logged' || r.status === 'done') && r.start === start && r.stop === stop);
  if (duplicate) return {existing: duplicate};
  // Keep each distinct active interval, but spend the workout credit only once.
  if (siblings.length) return {};
  const plan = sameDay.find(r => r.status === 'open' && !r.start && !r.stop && !r.actualMinutes);
  return {plan};
}
