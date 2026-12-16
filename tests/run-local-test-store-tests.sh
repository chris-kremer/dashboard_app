#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
test_build_dir="$(mktemp -d /tmp/tracker-local-tests.XXXXXX)"
trap 'rm -rf "$test_build_dir"' EXIT
model_sources=()
for source in TrackerDashboard/Models/*.swift TrackerDashboard/Storage/*.swift; do
  # Finder conflict copies are ignored by the app target as well.
  [[ "$source" == *" 2.swift" ]] || model_sources+=("$source")
done
sources=("${model_sources[@]}"
  TrackerDashboard/Networking/TrackerAPIClient.swift
  TrackerDashboard/Networking/LocalTestStore.swift
  TrackerDashboard/Networking/MediaAPIClient.swift
  TrackerDashboard/ViewModels/SyncController.swift
  TrackerDashboard/ViewModels/MediaSyncController.swift
  TrackerDashboard/Notifications/SleepReminderScheduler.swift
  TrackerDashboard/Notifications/PlanReminders.swift
  TrackerDashboard/Views/TrackerStyle.swift
  TrackerDashboardWidgets/WidgetChrome.swift
  TrackerDashboardWidgets/TrackerWidgetModels.swift
  TrackerDashboardWidgets/WidgetDashboardData.swift
  TrackerDashboardWidgets/TimelineChartWidget.swift
  TrackerDashboardWatch/WatchDay.swift
  TrackerDashboardWatch/WatchService.swift
  tests/LocalTestStoreTests.swift)
# Compile an immutable copy so cloud-file hydration cannot change input metadata
# while Swift is compiling the source files.
isolated_sources=()
for source in "${sources[@]}"; do
  destination="$test_build_dir/sources/$source"
  mkdir -p "$(dirname "$destination")"
  cp "$source" "$destination"
  isolated_sources+=("$destination")
done
xcrun swiftc -disable-sandbox -parse-as-library -swift-version 5 -module-cache-path "$test_build_dir/modules" \
  "${isolated_sources[@]}" \
  -o "$test_build_dir/local-tests"
"$test_build_dir/local-tests"
