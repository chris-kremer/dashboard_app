# Health sleep across iPhone and Mac

The iPhone previously saved Health sleep only in its local App Group cache. That
cache is not shared between devices, so the Mac never received Health sleep.

## Behavior

- On iPhone, Settings → **Sync Health sleep between devices** opts in to uploading
  sleep intervals and stages to the existing private Pumpkin Planner backend. The setting
  defaults off. Disabling it stops future uploads; existing shared records remain.
- Foreground refreshes and the existing Health observer upload changed sleep.
  Unchanged samples do not create repeated uploads. Failed uploads retain local
  sleep and retry on the next refresh. Concurrent observer updates are coalesced.
- The authenticated `PUT /health/sleep` endpoint stores one Health record per date
  in the existing Durable Object, separately from manual sleep and project data.
  An older retry cannot replace a newer record. The app token is required for
  reads and writes; the browser add-on token does not authorize Health access.
- `GET /snapshot?date=...` includes optional `healthSleep` data. Both apps cache
  it, and Mac Insights and Timeline display it. Historical Timeline reads use the
  selected day's Health record. A sleep-storage outage preserves ordinary
  dashboard data and reports `healthSleepError` instead of erasing cached sleep.
- Manual sleep rows, alarm times, planned wake times, and existing HealthKit
  permissions remain independent. Missing sleep cannot display yesterday's cache.

## December 2026 app changes

On iPhone, use **Sync Health sleep to Mac** in Today’s Logged Today card, or
enable **Sync Health sleep between devices** in Settings. Both actions use the
same switch. The phone checks today and the six previous days against the
private backend. **Sync last 7 days** retries the check. Automatic checks run
once per day per app session alongside ongoing updates to today's record.

The historical check uses authenticated `GET /health/sleep?date=...` reads and
uploads changed records only. It never writes historical snapshots to the
current dashboard. The Mac can then refresh with ⌘R. In Insights, ⌘R also
refreshes the six prior days of cached totals. No change to the deployed
Worker is required.

- Time coverage and Timeline use the actual sleep intervals clipped to the
  selected date. Awake stretches between sessions remain unlogged unless
  another activity covers them. Night duration includes pre-midnight sleep.
- The manual form uses the wake date, assumes an earlier calendar day for a
  bedtime later than the wake time, and stores the alarm as planned wake.
  The calculated delay is zero when waking early. Health takes precedence.
- The scheduled morning reminder skips days with a Health sleep record.
- Device verification needs a connected iPhone with sleep read permission.
  Check one overnight date and one date with a nap. Confirm that ⌘R on the
  Mac shows the same duration, that the nap stays separate on Timeline, and
  that repeating sync adds no manual sleep row.

## Release baseline

The Worker source was aligned with the current upstream iPhone release at
`b54eead1a7f8a71881f00c7d640ab3d2b986118d` before adding this endpoint. This retains
the already deployed project coordinator, task identity, and nudge behavior.
No new Durable Object binding or migration is needed for Health sleep.

The iPhone release source uses that upstream UI and the shared fixes from this
checkout. It is staged in `DerivedData/SleepSync/iOSSource`; local iOS screen and
widget edits in this checkout are preserved.

## Verification — October 27, 2026

- All 60 Worker tests pass, including authenticated upload → Mac snapshot,
  stages/overnight times, date isolation, stale retries, invalid data, and outages.
- TypeScript strict type checking passes.
- The Swift suite passes with fictional sleep and a rejecting URLProtocol. It
  covers opt-in, two persistent clients, controller/widget cache loading, manual
  sleep preservation, stale retries, date isolation, outages, and old snapshots.
- Universal Mac Release and iPhone device Release builds pass. iPhone builds use
  normal Xcode services outside the sandbox; sandboxed asset compilation could
  not reach the installed simulator services.
- Worker deployment dry run passes. The built bundle is in
  `DerivedData/SleepSync/backend-bundle`.
- After user approval, the Worker was deployed successfully on October 27, 2026
  as version `dd0e60d2-02ed-4704-a37e-551f785a42e5`, preserving configured variables
  and secrets. The live health check returns 200; unauthenticated Health sleep
  requests return 401. No synthetic Health records were written to production.
- Signed Mac update is at `DerivedData/SleepSync/Tracker-Dashboard-Mac-update.zip`. The
  running Mac app has been left open as requested. After approval, the signed
  iPhone update (archive 3.1, build 20) was uploaded successfully to App Store
  Connect on October 27, 2026. Xcode reported **Upload succeeded** and
  **Uploaded package is processing**. The upload also includes the future-task
  dashboard and project-conflict fixes. Actual Health records were not uploaded
  in testing; iPhone installation and the Health sync opt-in remain user actions.

The Mac ZIP preserves its verified signature. The synced workspace adds Finder
metadata to unpacked app bundles, so extract the update outside the synced folder
before installation. Likewise, copy the iPhone archive to a temporary directory
with `ditto --noextattr --norsrc` before signing/exporting it.

After release, install the iPhone update, enable Health sleep sync once, and
refresh the updated Mac app. Health data from the old iPhone cache alone cannot
be retrieved by the Mac until the iPhone publishes it.
