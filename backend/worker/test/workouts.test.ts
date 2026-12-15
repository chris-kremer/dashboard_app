import { afterEach, beforeEach, expect, it, vi } from 'vitest';
import { ProjectCoordinator } from '../src/projects';
import type { Env } from '../src/types';

const date = '2026-12-15';
const workout = { date, task: 'Walking Outdoor', category: 'sports', priority: 2, estimateMinutes: 30, status: 'logged', start: '11:00', stop: '11:20', source: 'healthkit-workout', sourceId: 'abc:segment:1' };
function plan(task = 'Walk', category = ' Sport ', id = 'plan') {
  const row = Array(21).fill('');
  Object.assign(row, {0: date, 1: task, 2: category, 3: 'keep', 4: 2, 5: 30, 11: 'open', 20: id});
  return row;
}
let rows: any[][], batches: number, loseResponse: boolean;
let c: ProjectCoordinator;
const post = (body = workout) => c.fetch(new Request('https://fixture/tasks',{method:'POST',body:JSON.stringify(body)}));
beforeEach(() => {
  rows = [plan()]; batches = 0; loseResponse = false;
  let queue = Promise.resolve();
  c = new ProjectCoordinator({storage:{get: async () => undefined}, blockConcurrencyWhile(fn:()=>Promise<Response>) {
    const next = queue.then(fn); queue = next.then(()=>{}); return next;
  }} as unknown as DurableObjectState, { SPREADSHEET_ID:'fixture', GOOGLE_SERVICE_ACCOUNT_JSON:'{"private_key":""}' } as Env);
  vi.spyOn(crypto.subtle,'importKey').mockResolvedValue({} as CryptoKey);
  vi.spyOn(crypto.subtle,'sign').mockResolvedValue(new ArrayBuffer(4));
  // Exercise actual Sheet serialization, mocking only the HTTP boundary.
  vi.stubGlobal('fetch', async (url:string, init:RequestInit) => {
    if (url.includes('oauth2.googleapis.com')) return Response.json({access_token:'test',expires_in:3600});
    if (url.endsWith('values:batchUpdate')) {
      batches++;
      for (const {range, values} of JSON.parse(String(init.body)).data) {
        const [, col, n] = range.match(/!([A-U])(\d+)/);
        if (col === 'A') rows[+n-2] = values[0];
        else rows[+n-2][col.charCodeAt(0)-65] = values[0][0];
      }
      if (loseResponse) { loseResponse = false; throw Error('lost response'); }
      return Response.json({});
    }
    const range = decodeURIComponent(new URL(url).pathname.split('/').pop()!);
    const single = range.match(/!A(\d+):U\d+$/);
    return Response.json({values: range.endsWith('!U1') ? [['task_id']] : range.endsWith('!A:A') ? [['Date'], ...rows.map(r=>[r[0]])] : single ? [rows[+single[1]-2]] : rows});
  });
});
afterEach(()=>{ vi.restoreAllMocks(); vi.unstubAllGlobals(); });

it('completes one plan in the same write; the workout alone carries time', async () => {
  expect((await post()).ok).toBe(true);
  expect(rows[0]).toEqual(Object.assign(plan(), {11:'done'}));
  expect(rows.filter(r=>r[9] && r[10]).map(r=>r.slice(9,12))).toEqual([['11:00','11:20','logged']]);
  expect(batches).toBe(1);
});
it('handles retries, competing imports, pauses and a second real workout', async () => {
  rows.push(plan('Walking','SPORTS','second'));
  loseResponse = true;
  expect((await post()).ok).toBe(false);
  await Promise.all([post(),post(),post({...workout,sourceId:'abc:segment:2',start:'11:25',stop:'11:35'})]);
  expect(rows.map(r=>r[11])).toEqual(['done','open','logged','logged']);
  await post({...workout,sourceId:'def:segment:1',start:'16:00',stop:'16:30'});
  expect(rows.map(r=>r[11])).toEqual(['done','done','logged','logged','logged']);
});
it('ignores wrong days, other categories, ambiguous titles, timers and closed plans', async () => {
  rows = [plan('Walk','Travel'),plan('Walk or run'),plan('Walking shoes'),plan('Run'),plan('Workout'),
    Object.assign(plan(),{0:'2026-12-14'}),Object.assign(plan(),{9:'10:00',11:'in_progress'}),Object.assign(plan(),{11:'cancelled'})];
  const saved = structuredClone(rows);
  await post(); expect(rows.slice(0,-1)).toEqual(saved); expect(rows.at(-1)?.[11]).toBe('logged');
});
it.each([['Go for a walk','Walking'],['5 km run','Running'],['Bike ride','Cycling'],['Swim','Swimming'],['Weights','Strength Training'],['Yoga','Yoga']])('matches %s to %s',async (title,task)=>{
  rows = [plan(title,'sports')]; await post({...workout,task}); expect(rows[0][11]).toBe('done');
});
it('does not repeat a legacy UUID or an already recorded identical session', async () => {
  rows.push(Object.assign(plan('Walking','sports','old'),{9:'11:00',10:'11:20',11:'logged',17:workout.source,18:'abc'}));
  await post(); await post({...workout,sourceId:'other:segment:1'}); expect(batches).toBe(0);
});
it('does not add the iOS placeholder workload to the planned estimate for every segment', async () => {
  await post(); await post({...workout,sourceId:'abc:segment:2',start:'11:25',stop:'11:35'});
  expect(rows.map(r => r[5])).toEqual([30, '', '']);
});
it('never matches a manual create', async () => {
  await post({...workout,source:'manual'}); expect(rows[0][11]).toBe('open');
});
