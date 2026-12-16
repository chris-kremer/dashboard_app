# Day Score

Open **Today → Day Score → Breakdown**. In **Insights → Score**, select a bar
to review one of the last seven dates. Pumpkin Planner calculates the points from the
same cached snapshots used for the other charts. A failed date fetch leaves
that day blank until data is available.

| Factor | Maximum | How points are earned |
| --- | ---: | --- |
| Logged time | 35 | Multiply 35 by the fraction logged since midnight. Past dates use the whole day. Overlapping intervals count once. |
| Priority tasks | 30 | Multiply 30 by the share of the day’s adjusted priority points completed, then round to the nearest whole point. |
| Sleep | 20 | Divide the Apple Sleep Score by five. A missing score uses 80 and contributes 16 points. Zero is valid. |
| Workout | 15 | One finished or logged workout earns the full bonus. Extra sessions and multiple HealthKit segments add no extra bonus. |

Each part rounds to whole points before adding. A day with 80% coverage,
12 of 18 adjusted priority points completed, a sleep score of 90 and a
workout earns 81 points.

Open, running, paused and finished tasks for that date contribute to the
total. Only finished tasks earn points. Cancelled tasks and activity logs
are excluded. Missing or nonpositive adjusted priority contributes zero.
If the day has no adjusted priority points, the task score is zero.
Rows sharing a task ID count once, using their highest adjusted priority
and any completed interval. Without a task ID, Pumpkin Planner uses the row ID.

The workout bonus recognizes HealthKit workouts and activities in Sports,
Sport, Workout, Workouts, Exercise, Fitness, Gym or Training. A finished
workout task can earn both bonuses.

## Apple Sleep Score

The HealthKit SDK used for build 40 exposes sleep intervals and stages. The
calculated Apple Sleep Score must be entered from Apple Health in Breakdown.
Changing this number leaves sleeping hours and alarm times alone.

In build 62, connected Macs and iPhones with **Sync Health sleep between
devices** enabled default to sharing new scores by wake date. The **Sync
score between devices** toggle in Day Score lets you keep a specific score
on one device. Private test data stays separate. Clear a device-only score
to use the shared number or the default of 80.

The first synced iPhone refresh fills missing scores from the current day
and the previous six days. Only legacy local scores are eligible. A different
existing shared score is preserved, and a conflicting local number remains
a device-only override. Interrupted transfers retry on refresh. Use **Sync
last 7 days** in Settings to retry immediately. Refresh the other device
or reload the Insights chart for historical dates.

PATCH /health/sleep accepts date, appleSleepScore (0 through 100 or null)
and onlyIfMissing. A shared clear is explicit and prevents an old score
from being restored by backfill. Health imports and score changes are
stored independently. A score without sleep intervals never creates a
sleep log. Older clients need build 62 to edit a score saved by this version.
