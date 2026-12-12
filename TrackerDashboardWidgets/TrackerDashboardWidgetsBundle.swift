import WidgetKit
import SwiftUI

@main
struct TrackerDashboardWidgetsBundle: WidgetBundle {
    var body: some Widget {
#if os(watchOS)
        LockScreenStatusWidget()
#else
        TopTaskWidget()
        TaskListWidget()
        TimelineChartWidget()
        LockScreenStatusWidget()
        FocusNowWidget()
        UpNextWidget()
        QuickWinsWidget()
        DeepWorkWidget()
        DailyBriefWidget()
        TimeLeftWidget()
        FocusStatsWidget()
        DayBalanceWidget()
        CategoryMixWidget()
        SleepSummaryWidget()
#if os(iOS)
        TaskLiveActivityWidget()
#endif
#endif
    }
}
