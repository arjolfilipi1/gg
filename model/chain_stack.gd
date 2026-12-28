class_name ChainStack
extends RefCounted

class StackItem extends RefCounted:
	var card: CardTypes.CardInstance
	var spell_speed: int
	var caster_id: int
	var target_pos: Vector2i # Optional target tile/player
	var effect_payload: Dictionary = {}

var stack: Array[StackItem] = []

func is_empty() -> bool:
	return stack.is_empty()

func top_spell_speed() -> int:
	if stack.is_empty():
		return 0
	return stack.back().spell_speed

func can_respond_with(spell_speed: int) -> bool:
	if stack.is_empty():
		return true
	# Spell Speed 1 cannot respond to anything on the stack
	if spell_speed <= 1:
		return false
	return spell_speed >= top_spell_speed()

func push_item(item: StackItem) -> bool:
	if not can_respond_with(item.spell_speed):
		return false
	stack.append(item)
	return true

func pop_next() -> StackItem:
	if stack.is_empty():
		return null
	return stack.pop_back() # LIFO resolution
