class_name ManaResolver
extends RefCounted

# Returns a new Dictionary with the remaining pool if affordable, or null if not.
static func try_pay_cost(pool: Dictionary, cost: Dictionary) -> Variant:
	var remaining := pool.duplicate()
	var colorless_needed: int = cost.get(CardTypes.ManaColor.COLORLESS, 0)
	
	# 1. Pay specific colors first (exact match 1:1)
	for color in cost.keys():
		if color == CardTypes.ManaColor.COLORLESS:
			continue
		var needed: int = cost[color]
		var available: int = remaining.get(color, 0)
		var paid_exact: int = min(needed, available)
		remaining[color] = available - paid_exact
		var shortfall: int = needed - paid_exact
		
		# 2. Pay any shortfall using 2 of any other color (including colorless)
		if shortfall > 0:
			var tax_needed := shortfall * 2
			if not _deduct_generic(remaining, tax_needed):
				return null
	
	# 3. Pay colorless cost (1 of any color)
	if colorless_needed > 0:
		if not _deduct_generic(remaining, colorless_needed):
			return null
			
	return remaining

static func _deduct_generic(remaining: Dictionary, amount: int) -> bool:
	var to_pay := amount
	# Spend COLORLESS mana first to preserve colored mana for 1:1 costs
	var c_avail: int = remaining.get(CardTypes.ManaColor.COLORLESS, 0)
	var take_c: int = min(c_avail, to_pay)
	remaining[CardTypes.ManaColor.COLORLESS] = c_avail - take_c
	to_pay -= take_c
	
	if to_pay <= 0:
		return true
		
	for color in remaining.keys():
		if color == CardTypes.ManaColor.COLORLESS:
			continue
		var avail: int = remaining[color]
		var take: int = min(avail, to_pay)
		remaining[color] = avail - take
		to_pay -= take
		if to_pay <= 0:
			return true
			
	return false

static func add_to_pool(pool: Dictionary, production: Dictionary) -> void:
	for color in production.keys():
		pool[color] = pool.get(color, 0) + production[color]
