package handlers

import (
	"encoding/json"
	"net"
	"net/http"
	"testing"

	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
	"nimjump-backend/models"
)

func TestFailClosedReplayNeverCreditsClientClaimedRewards(t *testing.T) {
	_, r, store, _ := setupTestServer(t)

	// Create authenticated store player
	var authCtx fasthttp.RequestCtx
	authCtx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 13001})
	authCtx.Request.SetRequestURI("/backend/auth/session")
	authCtx.Request.Header.SetMethod(http.MethodPost)
	authCtx.Request.SetBodyString(`{"nickname":"CheatProbe"}`)
	r.Handler(&authCtx)
	if authCtx.Response.StatusCode() != 200 {
		t.Fatalf("auth/session failed: %d", authCtx.Response.StatusCode())
	}
	var authResp struct {
		Token    string `json:"token"`
		PlayerID string `json:"player_id"`
	}
	if err := json.Unmarshal(authCtx.Response.Body(), &authResp); err != nil {
		t.Fatalf("unmarshal auth: %v", err)
	}

	initInv, err := store.GetOrInitInventory(authResp.PlayerID)
	if err != nil {
		t.Fatalf("GetOrInitInventory: %v", err)
	}
	startChests := initInv.Chests
	startNIM := initInv.NIMBalance

	sd, exp, sig, sid := issueTestSeed(t, r, authResp.Token)
	rawClean := []byte{0x01 | (40 << 2), 0x01 | (40 << 2), 0x01 | (40 << 2)}
	payload, _ := json.Marshal(submitReq{
		Session:        sid,
		Seed:           sd,
		SeedSig:        sig,
		SeedExpiry:     exp,
		Score:          99999,
		Ticks:          120,
		Char:           0,
		PlayerID:       authResp.PlayerID,
		Nickname:       "CheatProbe",
		ReplayLog:      encodeBase64(rawClean),
		PlayerSeed:     sd,
		BossesDefeated: 9,
		ChestsFound:    5,
		NIMCollected:   5000,
	})

	var ctx fasthttp.RequestCtx
	ctx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 13002})
	ctx.Request.SetRequestURI("/backend/submit")
	ctx.Request.Header.SetMethod(http.MethodPost)
	ctx.Request.Header.Set("Authorization", "Bearer "+authResp.Token)
	ctx.Request.SetBody(payload)
	r.Handler(&ctx)
	if ctx.Response.StatusCode() != 200 {
		t.Fatalf("submit failed: %d %s", ctx.Response.StatusCode(), ctx.Response.Body())
	}

	var out map[string]any
	if err := json.Unmarshal(ctx.Response.Body(), &out); err != nil {
		t.Fatalf("unmarshal submit: %v", err)
	}
	if out["server_score"] != float64(0) || out["chests_earned"] != float64(0) {
		t.Fatalf("expected zero credited score/chests on fail-closed submit, got %+v", out)
	}

	saved, err := store.Get(sid)
	if err != nil || saved == nil {
		t.Fatalf("store.Get failed: %v", err)
	}
	if saved.State != models.StateReplayFailed || saved.ServerScore != 0 || saved.CoinsCollected != 0 {
		t.Fatalf("expected fail-closed StateReplayFailed with 0 rewards, got %+v", saved)
	}

	afterInv, err := store.GetOrInitInventory(authResp.PlayerID)
	if err != nil {
		t.Fatalf("GetOrInitInventory after: %v", err)
	}
	if afterInv.Chests != startChests || afterInv.NIMBalance != startNIM {
		t.Fatalf("client-claimed rewards mutated inventory! before=(%d,%d) after=(%d,%d)",
			startChests, startNIM, afterInv.Chests, afterInv.NIMBalance)
	}
}

func TestSantaHatOwnedAndUnequippableNeverReequips(t *testing.T) {
	_, r, store, _ := setupTestServer(t)

	var authCtx fasthttp.RequestCtx
	authCtx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 13010})
	authCtx.Request.SetRequestURI("/backend/auth/session")
	authCtx.Request.Header.SetMethod(http.MethodPost)
	authCtx.Request.SetBodyString(`{"nickname":"SantaTester"}`)
	r.Handler(&authCtx)
	var authResp struct {
		Token    string `json:"token"`
		PlayerID string `json:"player_id"`
	}
	_ = json.Unmarshal(authCtx.Response.Body(), &authResp)

	inv, err := store.GetOrInitInventory(authResp.PlayerID)
	if err != nil {
		t.Fatalf("GetOrInitInventory: %v", err)
	}
	if inv.Equipped["hat"] != game.SantaHatID {
		t.Fatalf("expected initial hat equipped=%q, got %q", game.SantaHatID, inv.Equipped["hat"])
	}
	foundSanta := false
	for _, id := range inv.OwnedCosmetics {
		if id == game.SantaHatID {
			foundSanta = true
			break
		}
	}
	if !foundSanta {
		t.Fatalf("expected %q in OwnedCosmetics, got %+v", game.SantaHatID, inv.OwnedCosmetics)
	}

	// Unequip hat via /backend/cosmetics/equip
	var eqCtx fasthttp.RequestCtx
	eqCtx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 13011})
	eqCtx.Request.SetRequestURI("/backend/cosmetics/equip")
	eqCtx.Request.Header.SetMethod(http.MethodPost)
	eqCtx.Request.Header.Set("Authorization", "Bearer "+authResp.Token)
	eqCtx.Request.SetBodyString(`{"slot":"hat","item_id":""}`)
	r.Handler(&eqCtx)
	if eqCtx.Response.StatusCode() != 200 {
		t.Fatalf("unequip hat failed: %d %s", eqCtx.Response.StatusCode(), eqCtx.Response.Body())
	}

	invAfter, err := store.GetOrInitInventory(authResp.PlayerID)
	if err != nil {
		t.Fatalf("GetOrInitInventory after unequip: %v", err)
	}
	if invAfter.Equipped["hat"] != "" {
		t.Fatalf("expected hat to stay unequipped after reload, got %q", invAfter.Equipped["hat"])
	}

	// Removed league routes must return 404
	var leagueCtx fasthttp.RequestCtx
	leagueCtx.SetRemoteAddr(&net.TCPAddr{IP: net.ParseIP("127.0.0.1"), Port: 13012})
	leagueCtx.Request.SetRequestURI("/backend/league/status")
	leagueCtx.Request.Header.SetMethod(http.MethodGet)
	r.Handler(&leagueCtx)
	if leagueCtx.Response.StatusCode() != 404 {
		t.Fatalf("expected /backend/league/status to return 404, got %d", leagueCtx.Response.StatusCode())
	}
}

func TestAdminPlayersChestsAndStreakCalendarConfig(t *testing.T) {
	_, r, store, _ := setupTestServer(t)
	tok, err := store.CreateAdminSession()
	if err != nil {
		t.Fatalf("CreateAdminSession: %v", err)
	}

	pid := store.NewGuestPlayerID()
	_, _ = store.GetOrInitInventory(pid)
	_, _ = store.AddChests(pid, 4)
	_, _ = store.AddNIMBalance(pid, 77)
	_ = store.TouchPlayerRegistry(pid, 1700000000)

	// Admin players list exposes chests and nim_balance
	var listCtx fasthttp.RequestCtx
	listCtx.Request.SetRequestURI("/backend/admin/players")
	listCtx.Request.Header.SetMethod(http.MethodGet)
	listCtx.Request.Header.SetCookie(adminCookieName, tok)
	r.Handler(&listCtx)
	if listCtx.Response.StatusCode() != 200 {
		t.Fatalf("admin players failed: %d %s", listCtx.Response.StatusCode(), listCtx.Response.Body())
	}
	var listOut struct {
		Players []map[string]any `json:"players"`
	}
	_ = json.Unmarshal(listCtx.Response.Body(), &listOut)
	matched := false
	for _, p := range listOut.Players {
		if p["player_id"] == pid {
			matched = true
			if p["chests"] != float64(5) || p["nim_balance"] != float64(77) {
				t.Fatalf("expected chests=5 nim_balance=77, got %+v", p)
			}
		}
	}
	if !matched {
		t.Fatalf("expected player %s in admin players list", pid)
	}

	// Admin sets custom 7-day streak calendar with chest rewards
	customCal := make([]game.StreakCalendarDay, 7)
	for i := 0; i < 7; i++ {
		customCal[i] = game.StreakCalendarDay{
			Day:    i + 1,
			Chests: i + 1,
			NIM:    (i + 1) * 5,
			Label:  "Custom",
			Mega:   i == 6,
		}
	}
	body, _ := json.Marshal(map[string]any{"streak_calendar": customCal})
	var cfgCtx fasthttp.RequestCtx
	cfgCtx.Request.SetRequestURI("/backend/admin/config")
	cfgCtx.Request.Header.SetMethod(http.MethodPost)
	cfgCtx.Request.Header.Set("Origin", "http://localhost:3000")
	cfgCtx.Request.Header.SetCookie(adminCookieName, tok)
	cfgCtx.Request.SetBody(body)
	r.Handler(&cfgCtx)
	if cfgCtx.Response.StatusCode() != 200 {
		t.Fatalf("admin set config failed: %d %s", cfgCtx.Response.StatusCode(), cfgCtx.Response.Body())
	}

	// Claim day 1 streak -> grants configured chests and NIM
	_, _ = store.RecordDailyActivity(pid)
	claim, cerr := store.ClaimStreakReward(pid, "127.0.0.1")
	if cerr != nil {
		t.Fatalf("ClaimStreakReward: %v", cerr)
	}
	if claim.Chests != 1 || claim.AmountNIM != 5 {
		t.Fatalf("expected custom day 1 reward (1 chest, 5 NIM), got %+v", claim)
	}
}
