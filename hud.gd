extends Control

const Game = preload("res://main.gd")
const CREAM := Color("#e6dfcc")
const MUTED := Color("#9aa194")
const AMBER := Color("#e0a952")
const MOON := Color("#93b2e0")
const RED := Color("#c9644f")
const MINT := Color("#9ec7a4")
const WOOD := Color("#b07f4a")
const SCRAP := Color("#a3adb2")
const PANEL := Color(0.05, 0.06, 0.05, 0.78)
const MINIMAP := Rect2(826, 50, 120, 72)
const LABELS := {
	"wall": ["[1] WALL", "3 wood"],
	"turret": ["[2] TURRET", "4 wood  5 scrap"],
	"heal": ["[H] HEAL", "medkit"],
	"night": ["[N] NIGHT", "start it now"],
}

var game: Node2D


func _ready() -> void:
	texture_filter = CanvasItem.TEXTURE_FILTER_NEAREST


func _process(_delta: float) -> void:
	queue_redraw()


func _draw() -> void:
	if game == null:
		return
	var is_night: bool = game.phase == Game.Phase.NIGHT
	_draw_top_bar(is_night)
	_draw_minimap()
	_draw_buttons()
	_draw_hints(is_night)

	if game.message_time > 0.0:
		var alpha := clampf(game.message_time * 2.0, 0.0, 1.0)
		var width := _width(game.message, 17)
		draw_rect(Rect2(480 - width * 0.5 - 14, 54, width + 28, 30), Color(PANEL, PANEL.a * alpha))
		_text(Vector2(480 - width * 0.5, 75), game.message, 17, Color(CREAM, alpha))
	if game.phase == Game.Phase.DAY and game.day_left < Game.DUSK:
		var warning := "Night falls in %d" % ceili(game.day_left)
		_text(Vector2(480 - _width(warning, 15) * 0.5, 108), warning, 15, Color(RED, 0.6 + 0.4 * sin(game.clock * 6.0)))

	if game.touch_index != -1:
		draw_circle(game.touch_origin, Game.JOYSTICK_RADIUS, Color(0.70, 0.83, 0.77, 0.14), true, -1.0, true)
		draw_arc(game.touch_origin, Game.JOYSTICK_RADIUS, 0.0, TAU, 32, Color(0.70, 0.83, 0.77, 0.5), 1.5, true)
		draw_circle(game.touch_origin + game.touch_vector, 13.0, Color(0.73, 0.90, 0.82, 0.56), true, -1.0, true)

	if game.phase == Game.Phase.WON or game.phase == Game.Phase.LOST:
		_draw_result()


func _draw_top_bar(is_night: bool) -> void:
	draw_rect(Rect2(0, 0, 960, 42), PANEL)
	_text(Vector2(16, 29), ("NIGHT %d" if is_night else "DAY %d") % game.night, 22, MOON if is_night else AMBER)

	var bar := Rect2(118, 13, 120, 7)
	draw_rect(bar, Color("#262b26"))
	if is_night:
		var left: int = game.zombies.size() + game.spawn_queue.size()
		_text(Vector2(118, 35), "%d undead left" % left, 11, MUTED)
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * minf(1.0, left / 30.0), bar.size.y)), MOON)
	else:
		var length: float = Game.FIRST_DAY if game.night == 1 else Game.DAY_LENGTH
		draw_rect(Rect2(bar.position, Vector2(bar.size.x * game.day_left / length, bar.size.y)), AMBER)
		_text(Vector2(118, 35), "%ds of daylight" % ceili(game.day_left), 11, MUTED)

	_resource(Vector2(268, 13), WOOD, "%d" % game.wood, "wood")
	_resource(Vector2(348, 13), SCRAP, "%d" % game.scrap, "scrap")
	_resource(Vector2(428, 13), RED, "%d" % game.medkits, "medkit")

	_text(Vector2(512, 26), "HP", 13, MUTED)
	for i in range(Game.PLAYER_MAX_HP):
		draw_rect(Rect2(536 + i * 14, 17, 11, 9), RED if i < game.hp else Color("#363933"))
	_text(Vector2(690, 26), "HEARTH", 13, MUTED)
	var hearth := Rect2(752, 17, 194, 9)
	draw_rect(hearth, Color("#363933"))
	draw_rect(Rect2(hearth.position, Vector2(hearth.size.x * game.hearth_hp / Game.HEARTH_MAX_HP, hearth.size.y)), AMBER)


func _resource(at: Vector2, color: Color, amount: String, label: String) -> void:
	draw_rect(Rect2(at, Vector2(12, 12)), color)
	draw_rect(Rect2(at, Vector2(12, 12)), color.darkened(0.5), false, 1.0)
	_text(at + Vector2(18, 12), amount, 17, CREAM)
	_text(at + Vector2(0, 26), label, 10, MUTED)


func _draw_minimap() -> void:
	draw_rect(MINIMAP.grow(3), PANEL)
	draw_texture_rect(game.minimap, MINIMAP, false)
	var scale := MINIMAP.size / Game.WORLD.size
	for zombie in game.zombies:
		draw_rect(Rect2(MINIMAP.position + zombie.pos * scale - Vector2.ONE, Vector2(2, 2)), Color("#ff5a40"))
	var view := Rect2(MINIMAP.position + (game.cam_center - Game.VIEW * 0.5) * scale, Game.VIEW * scale)
	draw_rect(view, Color(1, 1, 1, 0.35), false, 1.0)
	draw_rect(Rect2(MINIMAP.position + game.player * scale - Vector2(1.5, 1.5), Vector2(3, 3)), Color.WHITE)


func _draw_buttons() -> void:
	for action: String in Game.BUTTONS:
		if action == "night" and game.phase != Game.Phase.DAY:
			continue
		var box: Rect2 = Game.BUTTONS[action]
		var enabled: bool = game.can_afford(action)
		var chosen: bool = (action == "wall" and game.selected == Game.Build.WALL) \
			or (action == "turret" and game.selected == Game.Build.TURRET)
		draw_rect(box, PANEL)
		draw_rect(box, AMBER if chosen else Color("#4b524a"), false, 2.0)
		var label: Array = LABELS[action]
		var title_color := CREAM if enabled else Color(CREAM, 0.35)
		var subtitle: String = label[1] if action != "heal" else "medkit x%d" % game.medkits
		_text(Vector2(box.get_center().x - _width(label[0], 14) * 0.5, box.position.y + 23), label[0], 14, title_color)
		_text(Vector2(box.get_center().x - _width(subtitle, 11) * 0.5, box.position.y + 41), subtitle, 11, MUTED if enabled else Color(RED, 0.8))


func _draw_hints(is_night: bool) -> void:
	var lines := [
		"Stand next to trees and wrecks to gather. Crates open on touch.",
		"Seal the 4 red gaps of the house before dark. Turrets shoot by themselves.",
	] if not is_night else [
		"Your gun fires on its own. Zombies smash walls standing in their way.",
		"Build on a damaged wall to repair it for 1 wood.",
	]
	lines.append("Move: WASD / drag on the left   Build: click or tap a tile, Space = front tile")
	draw_rect(Rect2(0, 418, 540, 62), Color(PANEL, 0.55))
	for i in range(lines.size()):
		_text(Vector2(12, 436 + i * 16), lines[i], 12, MUTED if i < 2 else Color(MUTED, 0.75))


func _draw_result() -> void:
	draw_rect(Rect2(0, 0, 960, 480), Color(0.02, 0.03, 0.04, 0.78))
	draw_rect(Rect2(270, 137, 420, 214), Color("#171b17"))
	draw_rect(Rect2(270, 137, 420, 214), Color("#565d55"), false, 2.0)
	if game.phase == Game.Phase.WON:
		_center_text(197, "The hearth survived", 34, AMBER)
		_center_text(236, "%d nights held  /  %d undead put down" % [Game.NIGHTS_TO_WIN, game.kills], 17, CREAM)
	else:
		_center_text(197, game.lose_reason, 34, RED)
		var held: int = game.night - 1
		_center_text(236, "Nights survived: %d  /  Undead put down: %d" % [held, game.kills], 17, CREAM)
	draw_rect(Game.RETRY_BUTTON, MINT)
	_center_text(314, "Play again", 20, Color("#19231e"))


func _width(message: String, size: int) -> float:
	return ThemeDB.fallback_font.get_string_size(message, HORIZONTAL_ALIGNMENT_LEFT, -1, size).x


func _text(at: Vector2, message: String, size: int, color: Color) -> void:
	draw_string(ThemeDB.fallback_font, at, message, HORIZONTAL_ALIGNMENT_LEFT, -1, size, color)


func _center_text(y: float, message: String, size: int, color: Color) -> void:
	_text(Vector2((960.0 - _width(message, size)) * 0.5, y), message, size, color)
