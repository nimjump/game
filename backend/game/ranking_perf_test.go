package game

import "testing"

func BenchmarkRankingRebuild(b *testing.B) {
	st := seedBenchmarkSessions(b, 150)
	daily, _ := CurrentPeriods()
	b.ReportAllocs()
	b.ResetTimer()
	for i := 0; i < b.N; i++ {
		st.invalidateLeaderboardCache()
		if len(st.getRankedLeaderboardSummaries("daily", daily)) == 0 {
			b.Fatal("empty")
		}
	}
}
