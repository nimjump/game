package game

// cosmetics.go — Hero unlock progression, shard chests & cosmetics catalog.
// Matches all 19 shipped cosmetic assets under godot-game/assets/cosmetics/
// and all 5 playable heroes under godot-game/assets/players/.

import (
	"crypto/rand"
	"encoding/json"
	"fmt"
	"hash/fnv"
	"log"
	"math/big"
	"strings"
	"sync"
	"time"

	badger "github.com/dgraph-io/badger/v4"

	"nimjump-backend/models"
)

const (
	cosmeticsKeyPrefix = "cosmetics:"
	inventoryKeyPrefix = "inv:"
	StoreChestCost     = 100
)

// cosmeticsLocks — fixed-size sharded mutex array serializing read-modify-write
// access to PlayerCosmetics and PlayerInventory records without unbounded growth.
var cosmeticsLockShards [256]sync.Mutex

func cosmeticsLock(playerID string) *sync.Mutex {
	h := fnv.New32a()
	_, _ = h.Write([]byte(playerID))
	return &cosmeticsLockShards[h.Sum32()&255]
}

var HeroCatalog = []models.HeroItem{
	{Idx: 0, CharIdx: 0, ID: "bunny1", Name: "Cocoa", Desc: "Fast + Light", Description: "Fast + Light", Rarity: "common"},
	{Idx: 1, CharIdx: 1, ID: "bunny2", Name: "Lilac", Desc: "Heavy + Strong", Description: "Heavy + Strong", Rarity: "rare"},
	{Idx: 2, CharIdx: 2, ID: "bunny3", Name: "Specs", Desc: "Balanced", Description: "Balanced", Rarity: "rare"},
	{Idx: 3, CharIdx: 3, ID: "bunny4", Name: "Topper", Desc: "Strong + Slow", Description: "Strong + Slow", Rarity: "epic"},
	{Idx: 4, CharIdx: 4, ID: "bunny5", Name: "Rosie", Desc: "Light + Bouncy", Description: "Light + Bouncy", Rarity: "legendary"},
}

const SantaHatID = "hat_santa"

// CosmeticCatalog — matches exact shipped files under godot-game/assets/cosmetics/.
var CosmeticCatalog = []models.CosmeticItem{
	// Hats
	{ID: SantaHatID, Name: "Santa Hat", Slot: "hat", Rarity: "common", PriceNIM: 0},
	{ID: "hat_aviator", Name: "Aviator Cap", Slot: "hat", Rarity: "common", PriceNIM: 5},
	{ID: "hat_viking", Name: "Viking Helm", Slot: "hat", Rarity: "rare", PriceNIM: 8},
	{ID: "hat_halo", Name: "Angel Halo", Slot: "hat", Rarity: "epic", PriceNIM: 15},
	{ID: "hat_wizard", Name: "Wizard Hat", Slot: "hat", Rarity: "epic", PriceNIM: 12},
	{ID: "hat_crown", Name: "Royal Crown", Slot: "hat", Rarity: "legendary", PriceNIM: 20},

	// Glasses
	{ID: "glasses_nerd", Name: "Nerd Glasses", Slot: "glasses", Rarity: "common", PriceNIM: 4},
	{ID: "glasses_shades", Name: "Cool Shades", Slot: "glasses", Rarity: "common", PriceNIM: 5},
	{ID: "glasses_monocle", Name: "Gold Monocle", Slot: "glasses", Rarity: "rare", PriceNIM: 8},
	{ID: "glasses_star", Name: "Star Shades", Slot: "glasses", Rarity: "epic", PriceNIM: 10},
	{ID: "glasses_visor", Name: "Cyber Visor", Slot: "glasses", Rarity: "legendary", PriceNIM: 18},

	// Outfits
	{ID: "outfit_scarf", Name: "Cozy Scarf", Slot: "outfit", Rarity: "common", PriceNIM: 6},
	{ID: "outfit_vest", Name: "Explorer Vest", Slot: "outfit", Rarity: "rare", PriceNIM: 10},
	{ID: "outfit_cape", Name: "Hero Cape", Slot: "outfit", Rarity: "epic", PriceNIM: 16},
	{ID: "outfit_cloak", Name: "Mystic Cloak", Slot: "outfit", Rarity: "epic", PriceNIM: 18},
	{ID: "outfit_astro", Name: "Astro Suit", Slot: "outfit", Rarity: "legendary", PriceNIM: 25},

	// Shoes
	{ID: "shoes_ninja", Name: "Ninja Tabi", Slot: "shoes", Rarity: "common", PriceNIM: 6},
	{ID: "shoes_frost", Name: "Frost Boots", Slot: "shoes", Rarity: "rare", PriceNIM: 10},
	{ID: "shoes_gold", Name: "Golden Kicks", Slot: "shoes", Rarity: "epic", PriceNIM: 15},
	{ID: "shoes_rocket", Name: "Rocket Boots", Slot: "shoes", Rarity: "legendary", PriceNIM: 22},
}

var (
	shardReqCosmetic = map[string]int{"common": 3, "rare": 5, "epic": 8, "legendary": 12}
	shardReqHero     = map[string]int{"common": 3, "rare": 6, "epic": 10, "legendary": 14}
	rarityWeight     = map[string]int{"common": 55, "rare": 30, "epic": 12, "legendary": 4}
)

func cosmeticByID(id string) *models.CosmeticItem {
	for i := range CosmeticCatalog {
		if CosmeticCatalog[i].ID == id {
			return &CosmeticCatalog[i]
		}
	}
	return nil
}

func heroByIdx(idx int) *models.HeroItem {
	for i := range HeroCatalog {
		if HeroCatalog[i].Idx == idx {
			return &HeroCatalog[i]
		}
	}
	return nil
}

func heroShardKey(idx int) string {
	return fmt.Sprintf("char:%d", idx)
}

func cosmeticsKey(playerID string) []byte { return []byte(cosmeticsKeyPrefix + playerID) }
func inventoryKey(playerID string) []byte { return []byte(inventoryKeyPrefix + playerID) }

// GetCosmetics — reads legacy/cosmetic-purchase record for playerID.
func (s *Store) GetCosmetics(playerID string) models.PlayerCosmetics {
	var pc models.PlayerCosmetics
	_ = s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get(cosmeticsKey(playerID))
		if err != nil {
			return err
		}
		return item.Value(func(v []byte) error {
			return json.Unmarshal(v, &pc)
		})
	})
	if pc.Equipped == nil {
		pc.Equipped = map[string]string{}
	}
	if pc.Owned == nil {
		pc.Owned = []string{}
	}
	return pc
}

func (s *Store) saveCosmetics(playerID string, pc models.PlayerCosmetics) error {
	data, err := json.Marshal(pc)
	if err != nil {
		return err
	}
	return s.db.Update(func(txn *badger.Txn) error {
		return txn.Set(cosmeticsKey(playerID), data)
	})
}

func (s *Store) readInventoryUnlocked(playerID string) (models.PlayerInventory, bool) {
	var inv models.PlayerInventory
	found := false
	_ = s.db.View(func(txn *badger.Txn) error {
		item, err := txn.Get(inventoryKey(playerID))
		if err != nil {
			return err
		}
		found = true
		return item.Value(func(v []byte) error {
			return json.Unmarshal(v, &inv)
		})
	})
	return inv, found
}

func (s *Store) saveInventoryUnlocked(playerID string, inv models.PlayerInventory) error {
	data, err := json.Marshal(inv)
	if err != nil {
		return err
	}
	return s.db.Update(func(txn *badger.Txn) error {
		return txn.Set(inventoryKey(playerID), data)
	})
}

func containsInt(slice []int, v int) bool {
	for _, x := range slice {
		if x == v {
			return true
		}
	}
	return false
}

func containsStr(slice []string, v string) bool {
	for _, x := range slice {
		if x == v {
			return true
		}
	}
	return false
}

func normalizeInventory(inv *models.PlayerInventory, pc models.PlayerCosmetics) {
	if !containsInt(inv.UnlockedChars, 0) {
		inv.UnlockedChars = append([]int{0}, inv.UnlockedChars...)
	}
	if !containsInt(inv.UnlockedChars, inv.SelectedChar) {
		inv.SelectedChar = 0
	}
	if inv.Shards == nil {
		inv.Shards = map[string]int{}
	}
	if inv.Equipped == nil {
		inv.Equipped = map[string]string{}
	}
	if inv.OwnedCosmetics == nil {
		inv.OwnedCosmetics = []string{}
	}
	for _, id := range pc.Owned {
		if !containsStr(inv.OwnedCosmetics, id) {
			inv.OwnedCosmetics = append(inv.OwnedCosmetics, id)
		}
	}
	for slot, id := range pc.Equipped {
		if _, exists := inv.Equipped[slot]; !exists && id != "" {
			inv.Equipped[slot] = id
		}
	}
	if !containsStr(inv.OwnedCosmetics, SantaHatID) {
		inv.OwnedCosmetics = append([]string{SantaHatID}, inv.OwnedCosmetics...)
	}
	// Purge any unknown/removed cosmetic IDs cleanly
	for slot, id := range inv.Equipped {
		if id == "" || cosmeticByID(id) == nil {
			delete(inv.Equipped, slot)
		}
	}
	inv.Initialized = true
}

func newDefaultInventory() models.PlayerInventory {
	return models.PlayerInventory{
		UnlockedChars:  []int{0},
		SelectedChar:   0,
		OwnedCosmetics: []string{SantaHatID},
		Shards:         map[string]int{},
		Equipped:       map[string]string{"hat": SantaHatID},
		Chests:         1,
		NIMBalance:     0,
		Initialized:    true,
	}
}

// ReadInventorySnapshot returns a read-only view of playerID's inventory without writing to DB.
func (s *Store) ReadInventorySnapshot(playerID string) models.PlayerInventory {
	if playerID == "" {
		return models.PlayerInventory{
			UnlockedChars:  []int{0},
			OwnedCosmetics: []string{SantaHatID},
			Shards:         map[string]int{},
			Equipped:       map[string]string{},
		}
	}
	inv, found := s.readInventoryUnlocked(playerID)
	pc := s.GetCosmetics(playerID)
	if !found || !inv.Initialized {
		inv = newDefaultInventory()
	}
	normalizeInventory(&inv, pc)
	return inv
}

// GetOrInitInventory — returns player's full progression inventory, initializing
// Cocoa (0), free Santa Hat, + 1 welcome treasure chest on first visit.
func (s *Store) GetOrInitInventory(playerID string) (models.PlayerInventory, error) {
	if playerID == "" {
		return models.PlayerInventory{
			UnlockedChars:  []int{0},
			OwnedCosmetics: []string{SantaHatID},
			Shards:         map[string]int{},
			Equipped:       map[string]string{},
		}, fmt.Errorf("missing_player_id")
	}
	lock := cosmeticsLock(playerID)
	lock.Lock()
	defer lock.Unlock()

	inv, found := s.readInventoryUnlocked(playerID)
	pc := s.GetCosmetics(playerID)
	if !found || !inv.Initialized {
		inv = newDefaultInventory()
		normalizeInventory(&inv, pc)
		if err := s.saveInventoryUnlocked(playerID, inv); err != nil {
			return inv, err
		}
		return inv, nil
	}
	normalizeInventory(&inv, pc)
	return inv, nil
}

// AddChests adds (or removes if positive) delta chests safely.
func (s *Store) AddChests(playerID string, delta int) (models.PlayerInventory, error) {
	if playerID == "" || delta <= 0 {
		return s.GetOrInitInventory(playerID)
	}
	lock := cosmeticsLock(playerID)
	lock.Lock()
	defer lock.Unlock()

	inv, found := s.readInventoryUnlocked(playerID)
	pc := s.GetCosmetics(playerID)
	if !found || !inv.Initialized {
		inv = newDefaultInventory()
	}
	normalizeInventory(&inv, pc)
	inv.Chests += delta
	if err := s.saveInventoryUnlocked(playerID, inv); err != nil {
		return inv, err
	}
	return inv, nil
}

// AddNIMBalance credits in-game NIM balance cleanly.
func (s *Store) AddNIMBalance(playerID string, delta int) (models.PlayerInventory, error) {
	if playerID == "" || delta <= 0 {
		return s.GetOrInitInventory(playerID)
	}
	lock := cosmeticsLock(playerID)
	lock.Lock()
	defer lock.Unlock()

	inv, found := s.readInventoryUnlocked(playerID)
	pc := s.GetCosmetics(playerID)
	if !found || !inv.Initialized {
		inv = newDefaultInventory()
	}
	normalizeInventory(&inv, pc)
	inv.NIMBalance += delta
	if err := s.saveInventoryUnlocked(playerID, inv); err != nil {
		return inv, err
	}
	return inv, nil
}

// SpendCoinsAndAddChest atomically deducts coinCost from NIMBalance and grants chests.
func (s *Store) SpendCoinsAndAddChest(playerID string, coinCost int, chests int) (models.PlayerInventory, error) {
	if playerID == "" {
		return models.PlayerInventory{}, fmt.Errorf("auth_required")
	}
	if coinCost <= 0 || chests <= 0 {
		return models.PlayerInventory{}, fmt.Errorf("invalid_amount")
	}
	lock := cosmeticsLock(playerID)
	lock.Lock()
	defer lock.Unlock()

	inv, found := s.readInventoryUnlocked(playerID)
	pc := s.GetCosmetics(playerID)
	if !found || !inv.Initialized {
		inv = newDefaultInventory()
	}
	normalizeInventory(&inv, pc)
	if inv.NIMBalance < coinCost {
		return inv, fmt.Errorf("insufficient_coins")
	}
	inv.NIMBalance -= coinCost
	inv.Chests += chests
	if err := s.saveInventoryUnlocked(playerID, inv); err != nil {
		return inv, err
	}
	return inv, nil
}

func cryptoRandInt(max int) int {
	if max <= 1 {
		return 0
	}
	n, err := rand.Int(rand.Reader, big.NewInt(int64(max)))
	if err != nil {
		return 0
	}
	return int(n.Int64())
}

// OpenChest consumes 1 chest, rolls a weighted shard drop (unlocking the hero/cosmetic
// once shard threshold is reached, or granting 10 NIM for duplicates), and persists.
func (s *Store) OpenChest(playerID string) (models.ChestOpenReward, models.PlayerInventory, error) {
	lock := cosmeticsLock(playerID)
	lock.Lock()
	defer lock.Unlock()

	inv, found := s.readInventoryUnlocked(playerID)
	pc := s.GetCosmetics(playerID)
	if !found || !inv.Initialized {
		inv = newDefaultInventory()
	}
	normalizeInventory(&inv, pc)

	if inv.Chests <= 0 {
		return models.ChestOpenReward{}, inv, fmt.Errorf("no_chests_available")
	}

	type candidate struct {
		kind    string
		charIdx int
		item    *models.CosmeticItem
		hero    *models.HeroItem
		weight  int
	}
	var lockedPool []candidate
	for i := range HeroCatalog {
		h := &HeroCatalog[i]
		if !containsInt(inv.UnlockedChars, h.Idx) {
			w := rarityWeight[h.Rarity]
			if w <= 0 {
				w = 10
			}
			// Give locked heroes slightly higher weight so hero unlocks feel exciting
			lockedPool = append(lockedPool, candidate{kind: "character", charIdx: h.Idx, hero: h, weight: w * 2})
		}
	}
	for i := range CosmeticCatalog {
		c := &CosmeticCatalog[i]
		if c.ID == SantaHatID {
			continue
		}
		if !containsStr(inv.OwnedCosmetics, c.ID) {
			w := rarityWeight[c.Rarity]
			if w <= 0 {
				w = 10
			}
			lockedPool = append(lockedPool, candidate{kind: "cosmetic", item: c, weight: w})
		}
	}

	inv.Chests--

	var reward models.ChestOpenReward
	if len(lockedPool) == 0 {
		// Everything already unlocked — pick a non-free showcase cosmetic & give 10 NIM refund
		var dupChoices []*models.CosmeticItem
		for i := range CosmeticCatalog {
			if CosmeticCatalog[i].ID != SantaHatID {
				dupChoices = append(dupChoices, &CosmeticCatalog[i])
			}
		}
		c := dupChoices[cryptoRandInt(len(dupChoices))]
		inv.NIMBalance += 10
		reward = models.ChestOpenReward{
			Kind:        "cosmetic",
			ID:          c.ID,
			Slot:        c.Slot,
			Name:        c.Name,
			Rarity:      c.Rarity,
			IsDuplicate: true,
			NIMRefund:   10,
		}
	} else {
		totalWeight := 0
		for _, c := range lockedPool {
			totalWeight += c.weight
		}
		roll := cryptoRandInt(totalWeight)
		picked := lockedPool[0]
		acc := 0
		for _, c := range lockedPool {
			acc += c.weight
			if roll < acc {
				picked = c
				break
			}
		}

		// Gain 1 or 2 shards (higher chance for 2 shards on common/rare)
		gain := 1
		if cryptoRandInt(100) < 35 {
			gain = 2
		}

		if picked.kind == "character" {
			h := picked.hero
			req := shardReqHero[h.Rarity]
			if req <= 0 {
				req = 6
			}
			sKey := heroShardKey(h.Idx)
			cur := inv.Shards[sKey] + gain
			unlockedNow := false
			if cur >= req {
				cur = req
				unlockedNow = true
				if !containsInt(inv.UnlockedChars, h.Idx) {
					inv.UnlockedChars = append(inv.UnlockedChars, h.Idx)
				}
			}
			inv.Shards[sKey] = cur
			reward = models.ChestOpenReward{
				Kind:           "character",
				ID:             h.ID,
				CharIdx:        h.Idx,
				Name:           h.Name,
				Rarity:         h.Rarity,
				ShardsGained:   gain,
				ShardsTotal:    cur,
				ShardsRequired: req,
				UnlockedNow:    unlockedNow,
			}
		} else {
			c := picked.item
			req := shardReqCosmetic[c.Rarity]
			if req <= 0 {
				req = 5
			}
			cur := inv.Shards[c.ID] + gain
			unlockedNow := false
			if cur >= req {
				cur = req
				unlockedNow = true
				if !containsStr(inv.OwnedCosmetics, c.ID) {
					inv.OwnedCosmetics = append(inv.OwnedCosmetics, c.ID)
				}
				if !containsStr(pc.Owned, c.ID) {
					pc.Owned = append(pc.Owned, c.ID)
					_ = s.saveCosmetics(playerID, pc)
				}
			}
			inv.Shards[c.ID] = cur
			reward = models.ChestOpenReward{
				Kind:           "cosmetic",
				ID:             c.ID,
				Slot:           c.Slot,
				Name:           c.Name,
				Rarity:         c.Rarity,
				ShardsGained:   gain,
				ShardsTotal:    cur,
				ShardsRequired: req,
				UnlockedNow:    unlockedNow,
			}
		}
	}

	if err := s.saveInventoryUnlocked(playerID, inv); err != nil {
		return models.ChestOpenReward{}, inv, err
	}
	log.Printf("[CHEST_OPEN] player=%s kind=%s id=%s shards=+%d unlocked=%v chests_left=%d",
		playerID[:min8s(playerID)], reward.Kind, reward.ID, reward.ShardsGained, reward.UnlockedNow, inv.Chests)
	return reward, inv, nil
}

// SelectCharacter — equips an unlocked hero character.
func (s *Store) SelectCharacter(playerID string, charIdx int) (models.PlayerInventory, error) {
	if heroByIdx(charIdx) == nil {
		return models.PlayerInventory{}, fmt.Errorf("unknown_character")
	}
	lock := cosmeticsLock(playerID)
	lock.Lock()
	defer lock.Unlock()

	inv, found := s.readInventoryUnlocked(playerID)
	pc := s.GetCosmetics(playerID)
	if !found || !inv.Initialized {
		inv = newDefaultInventory()
	}
	normalizeInventory(&inv, pc)

	if !containsInt(inv.UnlockedChars, charIdx) {
		return inv, fmt.Errorf("character_locked")
	}
	inv.SelectedChar = charIdx
	if err := s.saveInventoryUnlocked(playerID, inv); err != nil {
		return inv, err
	}
	return inv, nil
}

// IsCharacterUnlocked returns true if charIdx is unlocked for playerID.
func (s *Store) IsCharacterUnlocked(playerID string, charIdx int) bool {
	if charIdx == 0 {
		return true
	}
	inv, err := s.GetOrInitInventory(playerID)
	if err != nil {
		return charIdx == 0
	}
	return containsInt(inv.UnlockedChars, charIdx)
}

func ownsCosmetic(pc models.PlayerCosmetics, itemID string) bool {
	return containsStr(pc.Owned, itemID)
}

// CosmeticMemo — exported so handlers/cosmetics.go can hand the exact memo
// string to the client in the catalog response.
func CosmeticMemo(itemID, playerID string) string {
	return fmt.Sprintf("cosmetic:%s:%s", itemID, playerID)
}

// ConfirmCosmeticPurchase — RPC payment confirmation for NIM cosmetics.
func (s *Store) ConfirmCosmeticPurchase(playerID, itemID, txHash string) (models.PlayerCosmetics, error) {
	lock := cosmeticsLock(playerID)
	lock.Lock()
	defer lock.Unlock()

	item := cosmeticByID(itemID)
	if item == nil {
		return models.PlayerCosmetics{}, fmt.Errorf("unknown_item")
	}
	pc := s.GetCosmetics(playerID)
	if ownsCosmetic(pc, itemID) {
		return pc, nil
	}

	cfg := s.GetNimiqConfig()
	if cfg.WalletAddress == "" {
		return models.PlayerCosmetics{}, fmt.Errorf("app_wallet_not_configured")
	}
	expectedLuna := int64(item.PriceNIM * float64(NimLunaMultiplier))
	expectedMemo := CosmeticMemo(itemID, playerID)

	ok, verr := verifyIncomingPayment(cfg, txHash, expectedMemo, expectedLuna)
	if verr != nil {
		return models.PlayerCosmetics{}, fmt.Errorf("verify_failed: %w", verr)
	}
	if !ok {
		return models.PlayerCosmetics{}, fmt.Errorf("tx_does_not_match")
	}

	pc.Owned = append(pc.Owned, itemID)
	if err := s.saveCosmetics(playerID, pc); err != nil {
		return models.PlayerCosmetics{}, err
	}
	inv, found := s.readInventoryUnlocked(playerID)
	if found && inv.Initialized {
		normalizeInventory(&inv, pc)
		_ = s.saveInventoryUnlocked(playerID, inv)
	}
	log.Printf("[COSMETICS] purchase confirmed player=%s item=%s tx=%s", playerID, itemID, txHash)
	return pc, nil
}

// ReconcileCosmeticPayments — background safety net for lost confirm callbacks.
func (s *Store) ReconcileCosmeticPayments() {
	cfg := s.GetNimiqConfig()
	if cfg.WalletAddress == "" {
		return
	}
	txs, err := nimiqGetTransactionsByAddress(cfg.RPCURL, cfg.WalletAddress, 500)
	if err != nil {
		log.Printf("[COSMETICS] reconcile: tx list fetch failed: %v", err)
		return
	}
	for _, tx := range txs {
		toAddr, _ := tx["to"].(string)
		if !nimiqAddressesEqual(toAddr, cfg.WalletAddress) {
			continue
		}
		memo := decodeRecipientData(tx["recipientData"])
		if memo == "" {
			memo = decodeRecipientData(tx["data"])
		}
		if !strings.HasPrefix(memo, "cosmetic:") {
			continue
		}
		parts := strings.SplitN(memo, ":", 3)
		if len(parts) != 3 {
			continue
		}
		itemID, playerID := parts[1], parts[2]
		item := cosmeticByID(itemID)
		if item == nil || playerID == "" {
			continue
		}
		var valueLuna float64
		if v, ok := tx["value"].(float64); ok {
			valueLuna = v
		}
		expectedLuna := int64(item.PriceNIM * float64(NimLunaMultiplier))
		if int64(valueLuna) < expectedLuna {
			continue
		}
		hash, _ := tx["hash"].(string)

		func() {
			lock := cosmeticsLock(playerID)
			lock.Lock()
			defer lock.Unlock()

			pc := s.GetCosmetics(playerID)
			if ownsCosmetic(pc, itemID) {
				return
			}
			pc.Owned = append(pc.Owned, itemID)
			if serr := s.saveCosmetics(playerID, pc); serr != nil {
				log.Printf("[COSMETICS] reconcile: save failed player=%s item=%s: %v", playerID, itemID, serr)
				return
			}
			inv, found := s.readInventoryUnlocked(playerID)
			if found && inv.Initialized {
				normalizeInventory(&inv, pc)
				_ = s.saveInventoryUnlocked(playerID, inv)
			}
			log.Printf("[COSMETICS] reconcile: granted item=%s to player=%s tx=%s", itemID, playerID, hash)
		}()
	}
}

func (s *Store) StartCosmeticsReconciler() {
	go func() {
		time.Sleep(2 * time.Minute)
		SafeCall("ReconcileCosmeticPayments", s.ReconcileCosmeticPayments)
		ticker := time.NewTicker(10 * time.Minute)
		defer ticker.Stop()
		for range ticker.C {
			SafeCall("ReconcileCosmeticPayments", s.ReconcileCosmeticPayments)
		}
	}()
}

// EquipCosmetic equips/unequips an owned cosmetic on slot and keeps both
// PlayerCosmetics and PlayerInventory synchronized.
func (s *Store) EquipCosmetic(playerID, slot, itemID string) (models.PlayerCosmetics, error) {
	switch slot {
	case "hat", "glasses", "outfit", "shoes":
	default:
		return models.PlayerCosmetics{}, fmt.Errorf("invalid_slot")
	}

	lock := cosmeticsLock(playerID)
	lock.Lock()
	defer lock.Unlock()

	inv, found := s.readInventoryUnlocked(playerID)
	pc := s.GetCosmetics(playerID)
	if !found || !inv.Initialized {
		inv = newDefaultInventory()
	}
	normalizeInventory(&inv, pc)

	if itemID != "" {
		item := cosmeticByID(itemID)
		if item == nil {
			return pc, fmt.Errorf("unknown_item")
		}
		if item.Slot != slot {
			return pc, fmt.Errorf("slot_mismatch")
		}
		if !containsStr(inv.OwnedCosmetics, itemID) && !ownsCosmetic(pc, itemID) {
			return pc, fmt.Errorf("not_owned")
		}
	}
	if pc.Equipped == nil {
		pc.Equipped = map[string]string{}
	}
	if itemID == "" {
		delete(pc.Equipped, slot)
		delete(inv.Equipped, slot)
	} else {
		pc.Equipped[slot] = itemID
		inv.Equipped[slot] = itemID
	}
	if err := s.saveCosmetics(playerID, pc); err != nil {
		return pc, err
	}
	if err := s.saveInventoryUnlocked(playerID, inv); err != nil {
		return pc, err
	}
	return pc, nil
}
