package handlers

// cosmetics.go — Hero inventory, treasure chests & cosmetics HTTP handlers.
//
// Endpoints:
//   GET  /backend/inventory          -> characters + cosmetics catalog + player profile
//   POST /backend/chests/open        -> open 1 treasure chest -> shard drop + updated profile
//   POST /backend/character/select   -> {char_idx} -> equip unlocked hero
//   GET  /backend/cosmetics/catalog  -> full catalog + owned + equipped + profile
//   POST /backend/cosmetics/buy      -> {item_id, tx_hash}
//   POST /backend/cosmetics/equip    -> {slot, item_id}

import (
	"encoding/json"
	"log"

	"github.com/valyala/fasthttp"

	"nimjump-backend/game"
)

type itemOut struct {
	ID       string  `json:"id"`
	Name     string  `json:"name"`
	Slot     string  `json:"slot"`
	Rarity   string  `json:"rarity"`
	PriceNIM float64 `json:"price_nim"`
	PayMemo  string  `json:"pay_memo"`
}

// BuildClientProfile builds the unified player profile object expected by
// Main.gd (_apply_server_profile) and CustomizePanel.gd (apply_profile).
func (s *Server) BuildClientProfile(playerID string) map[string]any {
	inv, _ := s.Store.GetOrInitInventory(playerID)
	nick := ""
	if pn, err := s.Store.GetNickname(playerID); err == nil && pn != nil && pn.Nickname != "" {
		nick = pn.Nickname
	}
	canEarn := s.Store.CanEarnNIM(playerID)
	mode := "store"
	if canEarn {
		mode = "nimiq_pay"
	}
	out := map[string]any{
		"address":         playerID,
		"player_id":       playerID,
		"nickname":        nick,
		"mode":            mode,
		"can_earn_nim": canEarn,
		"coins":           inv.NIMBalance,
		"unlocked_chars":  inv.UnlockedChars,
		"selected_char":   inv.SelectedChar,
		"owned_cosmetics": inv.OwnedCosmetics,
		"shards":          inv.Shards,
		"equipped":        inv.Equipped,
		"chests":          inv.Chests,
		"nim_balance":     inv.NIMBalance,
	}
	return out
}

func buildCatalogOut(playerID string) []itemOut {
	out := make([]itemOut, 0, len(game.CosmeticCatalog))
	for _, item := range game.CosmeticCatalog {
		out = append(out, itemOut{
			ID:       item.ID,
			Name:     item.Name,
			Slot:     item.Slot,
			Rarity:   item.Rarity,
			PriceNIM: item.PriceNIM,
			PayMemo:  game.CosmeticMemo(item.ID, playerID),
		})
	}
	return out
}

// GET /backend/inventory
func (s *Server) handleInventory(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}
	writeJSON(ctx, 200, map[string]any{
		"ok":         true,
		"characters": game.HeroCatalog,
		"cosmetics":  buildCatalogOut(playerID),
		"profile":    s.BuildClientProfile(playerID),
	})
}

// POST /backend/chests/open
func (s *Server) handleChestsOpen(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}
	reward, _, err := s.Store.OpenChest(playerID)
	if err != nil {
		if err.Error() == "no_chests_available" {
			writeErr(ctx, 400, "no_chests_available")
			return
		}
		log.Printf("[CHEST] open error player=%s err=%v", playerID[:min8(playerID)], err)
		writeErr(ctx, 500, "open_chest_failed")
		return
	}
	writeJSON(ctx, 200, map[string]any{
		"ok":      true,
		"reward":  reward,
		"profile": s.BuildClientProfile(playerID),
	})
}

// POST /backend/store/buy-chest — spends 100 Game Coins for 1 Treasure Chest.
func (s *Server) handleStoreBuyChest(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}
	_, err := s.Store.SpendCoinsAndAddChest(playerID, game.StoreChestCost, 1)
	if err != nil {
		switch err.Error() {
		case "insufficient_coins", "auth_required", "invalid_amount":
			writeErr(ctx, 400, err.Error())
		default:
			log.Printf("[STORE] buy-chest error player=%s err=%v", playerID[:min8(playerID)], err)
			writeErr(ctx, 500, "buy_chest_failed")
		}
		return
	}
	writeJSON(ctx, 200, map[string]any{
		"ok":         true,
		"chest_cost": game.StoreChestCost,
		"profile":    s.BuildClientProfile(playerID),
	})
}

// POST /backend/character/select {"char_idx": 0}
func (s *Server) handleCharacterSelect(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}
	var req struct {
		CharIdx int `json:"char_idx"`
	}
	if err := json.Unmarshal(ctx.PostBody(), &req); err != nil {
		writeErr(ctx, 400, "bad_json")
		return
	}
	inv, err := s.Store.SelectCharacter(playerID, req.CharIdx)
	if err != nil {
		switch err.Error() {
		case "character_locked":
			writeErr(ctx, 403, "character_locked")
		case "unknown_character":
			writeErr(ctx, 400, "unknown_character")
		default:
			log.Printf("[COSMETICS] select char error player=%s err=%v", playerID[:min8(playerID)], err)
			writeErr(ctx, 500, "select_character_failed")
		}
		return
	}
	writeJSON(ctx, 200, map[string]any{
		"ok":            true,
		"selected_char": inv.SelectedChar,
		"profile":       s.BuildClientProfile(playerID),
	})
}

// POST /backend/cosmetics/equip  {"slot": "hat", "item_id": "hat_crown"}  (item_id="" -> unequip)
func (s *Server) handleCosmeticsEquip(ctx *fasthttp.RequestCtx) {
	playerID := s.tokenPlayerID(ctx)
	if playerID == "" {
		writeErr(ctx, 401, "auth_required")
		return
	}
	var req struct {
		Slot   string `json:"slot"`
		ItemID string `json:"item_id"`
	}
	if err := json.Unmarshal(ctx.PostBody(), &req); err != nil || req.Slot == "" {
		writeErr(ctx, 400, "missing_slot")
		return
	}
	pc, err := s.Store.EquipCosmetic(playerID, req.Slot, req.ItemID)
	if err != nil {
		switch err.Error() {
		case "invalid_slot", "unknown_item", "slot_mismatch", "not_owned":
			writeErr(ctx, 400, err.Error())
		default:
			log.Printf("[COSMETICS] equip error player=%s err=%v", playerID[:min8(playerID)], err)
			writeErr(ctx, 500, "equip_failed")
		}
		return
	}
	writeJSON(ctx, 200, map[string]any{
		"ok":       true,
		"owned":    pc.Owned,
		"equipped": pc.Equipped,
		"profile":  s.BuildClientProfile(playerID),
	})
}
