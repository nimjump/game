package models

// CosmeticItem — one purchasable/equippable cosmetic (hat, glasses, outfit,
// shoes). The catalog itself lives in backend/game/cosmetics.go and must match
// the texture filenames under godot-game/assets/cosmetics/<slot>/<id>.png.
type CosmeticItem struct {
	ID       string  `json:"id"`
	Name     string  `json:"name"`
	Slot     string  `json:"slot"`   // "hat" | "glasses" | "outfit" | "shoes"
	Rarity   string  `json:"rarity"` // "common" | "rare" | "epic" | "legendary"
	PriceNIM float64 `json:"price_nim"`
}

// HeroItem — playable character definition matching Client CHAR_NAMES / physics.
type HeroItem struct {
	Idx         int    `json:"idx"`
	CharIdx     int    `json:"char_idx"`
	ID          string `json:"id"`
	Name        string `json:"name"`
	Desc        string `json:"desc"`
	Description string `json:"description"`
	Rarity      string `json:"rarity"`
}

// PlayerCosmetics — one player's owned + currently-equipped cosmetics.
// Stored as a single JSON blob per player in Badger (key "cosmetics:<id>").
type PlayerCosmetics struct {
	Owned    []string          `json:"owned"`
	Equipped map[string]string `json:"equipped"` // slot -> item_id
}

// PlayerInventory — full server-authoritative progression inventory (key "inv:<id>").
type PlayerInventory struct {
	UnlockedChars  []int             `json:"unlocked_chars"`
	SelectedChar   int               `json:"selected_char"`
	OwnedCosmetics []string          `json:"owned_cosmetics"`
	Shards         map[string]int    `json:"shards"`
	Equipped       map[string]string `json:"equipped"`
	Chests             int               `json:"chests"`
	NIMBalance         int               `json:"nim_balance"`
	AdFree             bool              `json:"ad_free,omitempty"`
	StarterPackClaimed bool              `json:"starter_pack_claimed,omitempty"`
	Initialized        bool              `json:"initialized,omitempty"`
}

// ChestOpenReward — single chest drop returned by POST /backend/chests/open.
type ChestOpenReward struct {
	Kind           string `json:"kind"` // "character" | "cosmetic"
	ID             string `json:"id"`
	CharIdx        int    `json:"char_idx,omitempty"`
	Slot           string `json:"slot,omitempty"`
	Name           string `json:"name"`
	Rarity         string `json:"rarity"`
	ShardsGained   int    `json:"shards_gained"`
	ShardsTotal    int    `json:"shards_total"`
	ShardsRequired int    `json:"shards_required"`
	UnlockedNow    bool   `json:"unlocked_now"`
	IsDuplicate    bool   `json:"is_duplicate"`
	NIMRefund      int    `json:"nim_refund"`
}
