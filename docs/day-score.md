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

By default, the number is saved locally by wake date in the same cache as
the dashboard. Private test data stays separate. A local value takes precedence.
Clear the field and save to return to a shared value or the 80 default.

**Share with synced sleep** is available when Pumpkin Planner already has a synced
Health record for the selected date. On iPhone, Health sleep sync must also
be enabled. Select the option when saving to share the number with your
other device via Pumpkin Planner. Clear the field with sharing selected to remove
the shared score. Refresh the other device or refresh the chart for past dates.

The app reads the latest Health record before saving, preserves its timestamp,
and checks the response. A newer Health update can win a race. If the score
cannot be confirmed, refresh and check the number. Use build 40 or newer on
the importing iPhone so updated intervals preserve the optional score.
