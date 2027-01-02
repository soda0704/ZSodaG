class_name GlobalGameMenu
extends CanvasLayer
## Stable gameplay API; native views share one settings and network service.
const DISPLAY_CALIBRATION = preload("res://scenes/ui/display_calibration.tscn")
const MAIN_MENU_SCENE := "res://scenes/ui/main_menu.tscn"
var _display_calibration: Control

const GRAPHICS_SETTINGS = preload("res://scripts/ui/graphics_quality.gd")

enum MenuView { MAIN, SESSION, JOIN, SETTINGS, FEEDBACK }
@export_range(0.0, 1.0, 0.01) var lobby_background_opacity := 0.36
@export_range(0.0, 1.0, 0.01) var escape_background_opacity := 0.26
const MECHANICS_TEST_ROOM_SCENE := "res://scenes/levels/base_session.tscn"
const SETTINGS_DIRECTORY := "NorthernLab"
const SETTINGS_FILE := "launcher_settings.json"
const RESOLUTIONS := [Vector2i(1280, 720), Vector2i(1366, 768), Vector2i(1600, 900), Vector2i(1920, 1080), Vector2i(2560, 1440), Vector2i(3840, 2160)]
const WINDOW_MODES := ["fullscreen", "windowed", "maximized"]
const AUDIO_OPTIONS := ["EffectsVolume", "WeaponsVolume", "VehiclesVolume", "MachineryVolume", "AmbienceVolume", "BreathingVolume", "RoomReverb"]

@onready var audio_mix: AudioMixController = $AudioMix
var menu_root: Control
var shell: NorthernMenuShell
var main_panel: NorthernEscapeMenu
var session_panel: NorthernLobbyMenu
var join_panel: VBoxContainer
var settings_panel: NorthernSettingsMenu
var tester_feedback: NorthernTesterFeedback
var _feedback_origin: MenuView = MenuView.MAIN
var _feedback_return_to_scene := false
var _feedback_capture_busy := false
var _feedback_epoch := 0
var feedback_label: Label
var session_status_label: Label
var lobby_id_value: LineEdit
var lobby_id_input: LineEdit
var ready_button: Button
var start_game_button: Button
var dialog: NorthernMenuDialog
var _current_view: MenuView = MenuView.MAIN
var _settings_origin: MenuView = MenuView.MAIN
var _settings_return_to_main_scene := false
var _transition_in_progress := false
var _scene_transition_generation := 0
var _settings_data: Dictionary = {}
var _mouse_sensitivity_multiplier := 1.0
var _applied_display: Dictionary = {}
var _quitting := false

func _ready() -> void:
	var startup_check := "--startup-check" in OS.get_cmdline_user_args()
	if startup_check:
		# Menu setup can migrate a legacy save before calibration is shown.
		ProjectSettings.set_setting(ExpeditionSaveStore.ROOT_SETTING, "user://startup_check_%d/slots" % OS.get_process_id())
		ProjectSettings.set_setting(ExpeditionSaveStore.LEGACY_PATHS_SETTING, {})
		if "--check-menu" in OS.get_cmdline_user_args():
			ProjectSettings.set_setting("northern_lab/testing/settings_path", "user://startup_check_%d.json" % OS.get_process_id())
	process_mode = Node.PROCESS_MODE_ALWAYS
	get_tree().auto_accept_quit = false
	ensure_music_bus()
	_settings_data = load_settings_data()
	apply_settings_data()
	NorthernMenuStyle.install_cursor(self)
	menu_root = $MenuRoot
	shell = $MenuRoot/Shell
	shell.content.resized.connect(_fit_view_panels)
	main_panel = $MenuRoot/Shell/Content/ESC_MENU
	NorthernMenuStyle.fill(main_panel)
	main_panel.configure(self)
	tester_feedback = $MenuRoot/Shell/Content/TesterFeedback
	tester_feedback.back_requested.connect(close_feedback)
	session_panel = $MenuRoot/Shell/Content/LOBBY_MENU
	NorthernMenuStyle.fill(session_panel)
	session_panel.anchor_right = 0
	session_panel.offset_top = 0
	session_panel.configure(self)
	session_status_label = session_panel.session_status_label
	lobby_id_value = session_panel.lobby_id_value
	ready_button = session_panel.ready_button
	start_game_button = session_panel.start_button
	join_panel = $MenuRoot/Shell/Content/JoinPage
	NorthernMenuStyle.fill(join_panel)
	lobby_id_input = $MenuRoot/Shell/Content/JoinPage/LobbyInput
	lobby_id_input.text_submitted.connect(connect_to_lobby_from_text)
	join_panel.get_node("Connect").pressed.connect(func(): connect_to_lobby_from_text(lobby_id_input.text))
	feedback_label = NorthernMenuStyle.label("", 20, NorthernMenuStyle.MUTED)
	feedback_label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	menu_root.add_child(feedback_label)
	feedback_label.set_anchors_and_offsets_preset(Control.PRESET_BOTTOM_WIDE)
	feedback_label.offset_left = 90
	feedback_label.offset_top = -152
	feedback_label.offset_right = -90
	feedback_label.offset_bottom = -90
	connect_network_signals()
	show_view(MenuView.MAIN)
	_fit_view_panels()
	menu_root.hide()
	if startup_check:
		_run_startup_check.call_deferred()

func _fit_view_panels() -> void:
	var width := minf(1240.0, shell.content.size.x * 0.90)
	for panel in [session_panel, settings_panel]:
		if is_instance_valid(panel): panel.offset_right = width

func _exit_tree() -> void:
	NorthernCharacterSelection.finish_previews()
	NorthernMenuStyle.uninstall_cursor()

func _notification(what: int) -> void:
	if what == NOTIFICATION_WM_CLOSE_REQUEST:
		quit_with_save()

func quit_with_save(save_before_exit: bool = true) -> void:
	if _quitting:
		return
	var base := get_tree().get_first_node_in_group("base_gameplay_controller") as BaseGameplayController
	if save_before_exit and base != null and multiplayer.is_server() and base.progress_persistence_enabled:
		var message := "При выходе игра не сохраняется. Прогресс после последней ручной или утренней записи будет потерян."
		if SteamNetwork.has_active_session(): message += " Сессия закроется для обоих игроков."
		confirm("Выйти из игры?", message, [{"label": "Выйти", "action": quit_with_save.bind(false)}])
		return
	_quitting = true
	_finish_quit.call_deferred()

func _finish_quit() -> void:
	var tree := get_tree()
	tree.paused = false
	# Free the scene while audio/rendering servers still process frames. Quitting
	# immediately leaves an active Ogg decoder in the audio server's delete queue.
	var scene := tree.current_scene
	tree.current_scene = null
	if scene != null:
		scene.queue_free()
	await tree.process_frame
	await tree.create_timer(0.15, true, false, true).timeout
	tree.quit()

func _run_startup_check() -> void:
	var tree := get_tree()
	if "--check-menu" in OS.get_cmdline_user_args() and DisplayServer.get_name() == "headless":
		push_error("Menu frame check requires a display")
		tree.quit(1)
		return
	await tree.process_frame
	await tree.create_timer(0.4, true).timeout
	var scene := tree.current_scene
	if scene != null and scene.scene_file_path == "res://scenes/ui/startup.tscn":
		if not is_display_calibration_open() or not _display_calibration.startup:
			push_error("First launch did not show display calibration")
			tree.quit(1)
			return
		print("PASS packaged executable starts display calibration before the main menu")
		if "--check-menu" not in OS.get_cmdline_user_args():
			_display_calibration.queue_free()
			_display_calibration = null
			quit_with_save(false)
			return
		var deadline := Time.get_ticks_msec() + 60000
		while tree.current_scene == scene and Time.get_ticks_msec() < deadline:
			if is_display_calibration_open() and not _display_calibration.busy:
				_display_calibration.advance()
			await tree.process_frame
		await tree.process_frame
		await tree.create_timer(0.5, true).timeout
		scene = tree.current_scene
	if scene == null or scene.scene_file_path != "res://scenes/ui/main_menu.tscn":
		push_error("Packaged executable did not reach the main menu")
		tree.quit(1)
		return
	var music := scene.get_node_or_null("BackgroundMusic") as AudioStreamPlayer
	if music == null or not music.playing:
		push_error("Packaged executable did not start the menu music")
		tree.quit(1)
		return
	print("PASS packaged executable starts the main menu and music; checking normal shutdown")
	if "--check-menu" in OS.get_cmdline_user_args():
		await RenderingServer.frame_post_draw
		var frame := tree.root.get_texture().get_image()
		if frame == null or frame.is_empty():
			push_error("No rendered menu frame")
			tree.quit(1)
			return
		frame.resize(64, 36, Image.INTERPOLATE_BILINEAR)
		var colors := {}
		for x in 64:
			for y in 36:
				colors[frame.get_pixel(x, y).to_rgba32()] = true
		if colors.size() < 16:
			push_error("Blank menu frame")
			tree.quit(1)
			return
		print("PASS rendered menu on ", OS.get_name(), " ", Engine.get_architecture_name(), " ", DisplayServer.get_name(), " colors=", colors.size())
	quit_with_save(false)

func connect_network_signals() -> void:
	SteamNetwork.state_changed.connect(_on_network_state_changed)
	SteamNetwork.lobby_entered.connect(_on_lobby_entered)
	SteamNetwork.lobby_members_changed.connect(_on_lobby_members_changed)
	SteamNetwork.session_ready.connect(_on_session_ready)
	SteamNetwork.session_closed.connect(_on_session_closed)
	SteamNetwork.invite_join_requested.connect(_on_invite_join_requested)
	CoopLobby.ready_state_changed.connect(_on_ready_state_changed)
	CoopLobby.gameplay_started.connect(_on_gameplay_started)

func is_rebinding_controls() -> bool:
	return is_instance_valid(settings_panel) and settings_panel.is_visible_in_tree() and not settings_panel.waiting.is_empty()

func is_capturing_feedback_screenshot() -> bool:
	return _feedback_capture_busy

func _input(event: InputEvent) -> void:
	if is_display_calibration_open(): return
	if event is InputEventKey or event is InputEventJoypadButton:
		NorthernMenuStyle.keyboard_navigation = true
	elif event is InputEventJoypadMotion and absf(event.axis_value) > .4:
		NorthernMenuStyle.keyboard_navigation = true
	elif event is InputEventMouseMotion or event is InputEventMouseButton:
		NorthernMenuStyle.keyboard_navigation = false
		NorthernMenuStyle.touch_navigation = false
	elif event is InputEventScreenTouch or event is InputEventScreenDrag:
		NorthernMenuStyle.keyboard_navigation = false
		NorthernMenuStyle.touch_navigation = true
	_handle_feedback_shortcut(event)

func _handle_feedback_shortcut(event: InputEvent) -> bool:
	if not event.is_action_pressed("tester_feedback") or event.is_echo(): return false
	if _transition_in_progress or dialog != null or shell.busy or _feedback_capture_busy: return false
	if menu_root.visible and _current_view in [MenuView.SETTINGS, MenuView.FEEDBACK]: return false
	# A rebound letter must remain usable in console/text fields. Function
	# keys still open feedback, and journal focus cannot swallow the shortcut.
	var focused := get_viewport().gui_get_focus_owner()
	if event is InputEventKey and (focused is TextEdit or focused is LineEdit):
		var code: int = event.physical_keycode if event.physical_keycode != 0 else event.keycode
		if code < KEY_F1 or code > KEY_F35: return false
	open_feedback()
	get_viewport().set_input_as_handled()
	return true

func _unhandled_input(event: InputEvent) -> void:
	if is_display_calibration_open(): return
	if shell.busy and (event.is_action_pressed("ui_cancel") or event.is_action_pressed("pause")):
		shell.cancel_transition()
	if event.is_echo() or _transition_in_progress or dialog != null or shell.busy or _feedback_capture_busy:
		return
	if event.is_action_pressed("tester_feedback"):
		_handle_feedback_shortcut(event)
		return
	if not event.is_action_pressed("pause") and not (menu_root.visible and event.is_action_pressed("ui_cancel")):
		return
	var terminal := get_tree().get_first_node_in_group("terminal_ui")
	if terminal != null and not menu_root.visible:
		terminal.close_terminal()
		get_viewport().set_input_as_handled()
		return
	var journal := get_node_or_null("/root/QuestJournal")
	if journal != null and journal.is_journal_open():
		journal.close_journal()
	elif menu_root.visible:
		if _current_view == MenuView.FEEDBACK:
			tester_feedback.request_back()
		elif _current_view == MenuView.SETTINGS:
			settings_panel.request_back()
		else:
			close_menu()
	elif not _in_main_scene():
		var world := get_tree().get_first_node_in_group("network_gameplay_controller")
		var waiting: bool = world != null and world.has_method("is_waiting_for_arrival") and world.is_waiting_for_arrival()
		open_menu(MenuView.SESSION if waiting else MenuView.MAIN)
	else:
		return
	get_viewport().set_input_as_handled()

func _in_main_scene() -> bool:
	var scene := get_tree().current_scene
	return scene != null and scene.is_in_group("main_menu")

func _sync_main_overlay() -> void:
	var scene := get_tree().current_scene
	if scene != null and scene.has_method("set_overlay_visible"):
		scene.set_overlay_visible(menu_root.visible)

func open_menu(view: MenuView = MenuView.MAIN) -> void:
	var journal := get_node_or_null("/root/QuestJournal")
	if journal != null:
		journal.force_close()
	menu_root.show()
	shell.show()
	show_view(view)
	shell.appear()
	get_tree().paused = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_sync_main_overlay()

func show_view(view: MenuView) -> void:
	_current_view = view
	main_panel.visible = view == MenuView.MAIN
	session_panel.visible = view == MenuView.SESSION
	join_panel.visible = view == MenuView.JOIN
	if is_instance_valid(settings_panel):
		settings_panel.visible = view == MenuView.SETTINGS
	tester_feedback.visible = view == MenuView.FEEDBACK
	feedback_label.text = ""
	shell.rails(view != MenuView.MAIN)
	var lobby_context := view == MenuView.SESSION or (view == MenuView.SETTINGS and _settings_origin == MenuView.SESSION and not _settings_return_to_main_scene)
	var escape_context := not _in_main_scene() and (view == MenuView.MAIN or view == MenuView.SETTINGS or view == MenuView.FEEDBACK)
	shell.shade.color.a = lobby_background_opacity if lobby_context else (escape_background_opacity if escape_context else 0.26)
	shell.content.offset_right = -72 if view == MenuView.FEEDBACK else 0
	shell.top_rail.color.a = 0.0
	shell.bottom_rail.color.a = 0.0
	if view != MenuView.SETTINGS:
		shell.clear(shell.header)
		shell.clear(shell.footer)
		if view != MenuView.MAIN and view != MenuView.FEEDBACK:
			var spacer := Control.new()
			spacer.size_flags_horizontal = Control.SIZE_EXPAND_FILL
			shell.footer.add_child(spacer)
			if view == MenuView.SESSION:
				shell.footer.add_child(NorthernMenuStyle.button("Настройки", open_settings, 21))
			shell.footer.add_child(NorthernMenuStyle.button("ESC  Назад", close_menu, 21))
	match view:
		MenuView.MAIN:
			main_panel.refresh()
			main_panel.continue_button.grab_focus()
		MenuView.SESSION:
			refresh_session_ui()
			ready_button.grab_focus()
		MenuView.JOIN:
			lobby_id_input.grab_focus()
		MenuView.SETTINGS:
			pass
		MenuView.FEEDBACK:
			tester_feedback.title_input.grab_focus()

func open_feedback() -> void:
	if shell.busy or _transition_in_progress or dialog != null or _feedback_capture_busy:
		return
	if menu_root.visible and _current_view == MenuView.FEEDBACK: return
	_feedback_origin = _current_view if menu_root.visible else MenuView.MAIN
	_feedback_return_to_scene = not menu_root.visible
	var journal := get_node_or_null("/root/QuestJournal")
	var console := get_node_or_null("/root/DeveloperConsole")
	if console != null and console.opened: console.set_open(false)
	if not tester_feedback.has_draft():
		# A saved report starts a fresh form. Unsaved drafts survive Escape/reopening.
		tester_feedback.free()
		tester_feedback = preload("res://scenes/ui/tester_feedback.tscn").instantiate()
		shell.content.add_child(tester_feedback)
		tester_feedback.back_requested.connect(close_feedback)
		_feedback_capture_busy = true
		var epoch := _feedback_epoch
		var context := TesterFeedbackStore.collect_context(get_tree())
		var image := await _capture_feedback_image()
		_feedback_capture_busy = false
		if epoch != _feedback_epoch: return
		tester_feedback.begin(context, image)
	# Capture the actual journal before handing its input/view to the form.
	if journal != null: journal.force_close()
	menu_root.show()
	shell.show()
	show_view(MenuView.FEEDBACK)
	shell.appear()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_sync_main_overlay()

func _capture_feedback_image() -> Image:
	if DisplayServer.get_name() == "headless": return null
	var epoch := _feedback_epoch
	var was_visible := menu_root.visible
	menu_root.hide()
	# Keep gameplay input blocked while the menu is absent from the render.
	await RenderingServer.frame_post_draw
	if epoch != _feedback_epoch: return null
	var image := get_viewport().get_texture().get_image()
	menu_root.visible = was_visible
	return TesterFeedbackStore.prepare_image(image)

func capture_feedback_screenshot() -> void:
	if _feedback_capture_busy or _current_view != MenuView.FEEDBACK: return
	_feedback_capture_busy = true
	tester_feedback.set_busy(true)
	var epoch := _feedback_epoch
	var context := TesterFeedbackStore.collect_context(get_tree())
	var image := await _capture_feedback_image()
	_feedback_capture_busy = false
	if epoch != _feedback_epoch: return
	if image != null:
		tester_feedback.begin(context, image)
		tester_feedback.set_screenshot(image, true)
	else:
		tester_feedback.status.text = "Не удалось снять игру. Можно выбрать изображение с компьютера."
	tester_feedback.set_busy(false)

func close_feedback() -> void:
	if _feedback_capture_busy or tester_feedback._busy: return
	if _feedback_return_to_scene:
		shell.disappear(force_close_menu)
	else:
		shell.transition(show_view.bind(_feedback_origin))

func open_settings() -> void:
	if shell.busy or _transition_in_progress:
		return
	_settings_origin = _current_view
	_settings_return_to_main_scene = _in_main_scene() and not menu_root.visible
	var display := func():
		if is_instance_valid(settings_panel):
			settings_panel.free()
		settings_panel = NorthernSettingsMenu.new()
		shell.content.add_child(settings_panel)
		NorthernMenuStyle.fill(settings_panel)
		settings_panel.anchor_right = 0
		_fit_view_panels()
		settings_panel.configure(self, shell)
		settings_panel.back_requested.connect(close_settings)
		menu_root.show()
		show_view(MenuView.SETTINGS)
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_sync_main_overlay()
	if menu_root.visible:
		shell.transition(display)
	else:
		display.call()
		shell.appear()

func close_settings() -> void:
	if _settings_return_to_main_scene:
		shell.disappear(force_close_menu)
	else:
		shell.transition(show_view.bind(_settings_origin))

func close_menu() -> void:
	if _transition_in_progress or shell.busy:
		return
	if is_lobby_gate_active():
		feedback_label.text = "Дождитесь завершения подключения к Steam-лобби."
		return
	if _in_main_scene():
		shell.disappear(force_close_menu)
		return
	shell.disappear(force_close_menu)

func force_close_menu() -> void:
	_feedback_epoch += 1
	_feedback_capture_busy = false
	if is_instance_valid(tester_feedback):
		if not tester_feedback._sending: tester_feedback.set_busy(false)
		tester_feedback.file_dialog.hide()
		tester_feedback.get_node("ReportDialog").hide()
	shell.cancel_transition()
	if is_instance_valid(dialog):
		dialog.queue_free()
		dialog = null
	menu_root.hide()
	get_tree().paused = false
	Input.mouse_mode = Input.MOUSE_MODE_CAPTURED if get_tree().get_first_node_in_group("local_player") != null else Input.MOUSE_MODE_VISIBLE
	_sync_main_overlay()

func is_menu_open() -> bool:
	return is_display_calibration_open() or _feedback_capture_busy or (menu_root != null and menu_root.visible)

func is_lobby_gate_active() -> bool:
	return SteamNetwork.state in [SteamNetworkService.SessionState.CREATING_LOBBY, SteamNetworkService.SessionState.JOINING_LOBBY, SteamNetworkService.SessionState.CONNECTING]

func confirm(title: String, message: String, choices: Array) -> void:
	if is_instance_valid(dialog):
		return
	var was_open := menu_root.visible
	var previous_mouse_mode := Input.mouse_mode
	menu_root.show()
	if not was_open:
		shell.hide()
		feedback_label.hide()
	dialog = preload("res://scenes/ui/menu_dialog.tscn").instantiate()
	menu_root.add_child(dialog)
	var typed_choices: Array[Dictionary] = []
	for choice in choices:
		typed_choices.append(choice)
	dialog.closed.connect(func():
		dialog = null
		shell.show()
		feedback_label.show()
		if not was_open:
			menu_root.hide()
			Input.mouse_mode = previous_mouse_mode
		_sync_main_overlay()
	)
	dialog.present(title, message, typed_choices)
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	_sync_main_overlay()

func start_host_flow() -> void:
	if _transition_in_progress or not SteamNetwork.steam_available:
		return
	ExpeditionSaveStore.select_existing("coop")
	var previous_scope := BaseGameplayController.save_scope
	BaseGameplayController.save_scope = "coop"
	var summary := BaseGameplayController.get_saved_progress_summary()
	var has_save := BaseGameplayController.has_progress_save_file()
	BaseGameplayController.save_scope = previous_scope
	if not has_save:
		_begin_host_session(false)
		return
	var scene := get_tree().current_scene
	if scene is NorthernLabMainMenu:
		scene._show_checkpoint("coop")
		return
	confirm("Кооперативная экспедиция", "Сохранённая экспедиция · день %d.\nПродолжить или начать новую? Одиночный прогресс хранится отдельно." % int(summary.get("day_index", 1)), [
		{"label": "Продолжить", "disabled": summary.is_empty(), "action": _begin_host_session.bind(true)},
		{"label": "Новая экспедиция", "action": _confirm_new_coop_game},
	])

func _confirm_new_coop_game() -> void:
	confirm("Новая кооп-игра", "Заменить сохранение кооперативной экспедиции?", [{"label": "Начать заново", "action": _begin_host_session.bind(false)}])

func _begin_host_session(resume_checkpoint: bool, character_selected: bool = false, morning: String = "") -> void:
	if _transition_in_progress:
		return
	var main := get_tree().current_scene as NorthernLabMainMenu
	if not character_selected and main != null:
		main.show_character("host", resume_checkpoint, morning)
		return
	BaseGameplayController.save_scope = "coop"
	_transition_in_progress = true
	var scene_ready := await ensure_network_scene()
	_transition_in_progress = false
	open_menu(MenuView.SESSION)
	if not scene_ready:
		session_status_label.text = "Не удалось открыть базу."
		return
	get_tree().current_scene.call("configure_expedition", resume_checkpoint, morning)
	session_status_label.text = "Создаём Steam-лобби…"
	if not SteamNetwork.create_friends_lobby():
		session_status_label.text = "Steam не смог начать создание лобби."

func connect_to_lobby_from_text(value: String) -> void:
	var clean := value.strip_edges()
	if not clean.is_valid_int() or clean.length() < 16 or clean.length() > 19 or int(clean) <= 0:
		feedback_label.text = "Проверьте ID лобби: требуется числовой идентификатор Steam."
		lobby_id_input.grab_focus()
		return
	start_join_flow(int(clean))

func start_join_flow(target_lobby_id: int) -> void:
	if _transition_in_progress or not SteamNetwork.steam_available:
		return
	_transition_in_progress = true
	var scene_ready := await ensure_network_scene()
	_transition_in_progress = false
	open_menu(MenuView.SESSION)
	if not scene_ready:
		session_status_label.text = "Не удалось открыть базу."
		return
	if not SteamNetwork.join_lobby(target_lobby_id):
		session_status_label.text = "Не удалось начать подключение к лобби."

func _on_copy_lobby_id_pressed() -> void:
	if SteamNetwork.lobby_id > 0:
		DisplayServer.clipboard_set(str(SteamNetwork.lobby_id))
		feedback_label.text = "ID лобби скопирован."

func _on_invite_pressed() -> void:
	if not SteamNetwork.is_overlay_enabled():
		feedback_label.text = "Приглашения доступны при запуске через Steam. Можно отправить другу ID лобби."
	elif not SteamNetwork.open_invite_overlay():
		feedback_label.text = "Не удалось открыть приглашение Steam."

func _on_ready_pressed() -> void:
	var world := get_tree().get_first_node_in_group("network_gameplay_controller")
	if world != null and world.has_method("is_solo_arrival") and world.is_solo_arrival():
		world.begin_solo_arrival()
		return
	if CoopLobby.game_has_started:
		close_menu()
		return
	if not CoopLobby.set_local_ready(not CoopLobby.is_local_ready()):
		feedback_label.text = "Сетевая сессия ещё не готова."
	refresh_ready_ui()

func _on_start_game_pressed() -> void:
	if not CoopLobby.start_game():
		feedback_label.text = "Все подключённые игроки должны подтвердить готовность."
	refresh_ready_ui()

func _on_leave_lobby_pressed() -> void:
	confirm("Покинуть экспедицию?", "Текущая сессия будет закрыта.", [{"label": "Покинуть", "action": return_to_main_menu.bind("Вы покинули экспедицию.")}])

func _on_return_to_main_menu_pressed() -> void:
	var message := "При выходе игра не сохраняется. Прогресс после последней ручной или утренней записи будет потерян."
	if SteamNetwork.has_active_session():
		message += " Сессия закроется для обоих игроков." if multiplayer.is_server() else " Вы отключитесь от хоста; экспедиция у него продолжится."
	confirm("Вернуться в главное меню?", message, [{"label": "Главное меню", "action": return_to_main_menu.bind("Возврат из экспедиции.")}])

func refresh_network_ui() -> void:
	main_panel.refresh()
	refresh_session_ui()

func refresh_session_ui() -> void:
	session_panel.refresh()

func refresh_ready_ui() -> void:
	session_panel.refresh()

func _on_network_state_changed(state: SteamNetworkService.SessionState, message: String) -> void:
	if session_status_label != null:
		session_status_label.text = get_localized_state_message(state, message)
	refresh_network_ui()

func _on_lobby_entered(_lobby_id: int, _as_host: bool) -> void:
	refresh_session_ui()

func _on_lobby_members_changed(_members: Array[Dictionary]) -> void:
	refresh_session_ui()

func _on_session_ready(_as_host: bool) -> void:
	refresh_session_ui()
	force_close_menu()

func _on_session_closed(reason: String) -> void:
	_scene_transition_generation += 1
	_transition_in_progress = true
	call_deferred("_finish_return_to_main_menu", reason)

func _on_invite_join_requested(requested_lobby_id: int) -> void:
	lobby_id_input.text = str(requested_lobby_id)
	start_join_flow(requested_lobby_id)

func _on_ready_state_changed(_ready_states: Dictionary) -> void:
	refresh_ready_ui()

func _on_gameplay_started() -> void:
	force_close_menu()


func get_settings_path() -> String:
	if ProjectSettings.has_setting("northern_lab/testing/settings_path"):
		return str(ProjectSettings.get_setting("northern_lab/testing/settings_path"))
	var local_app_data := OS.get_environment("LOCALAPPDATA")
	if local_app_data.is_empty():
		return "user://%s" % SETTINGS_FILE
	return local_app_data.path_join(SETTINGS_DIRECTORY).path_join(SETTINGS_FILE)

func get_character_variant_id() -> int:
	return clampi(int(_settings_data.get("CharacterVariant", 0)), 0, 1)

func set_character_variant_id(variant_id: int) -> void:
	if variant_id not in [0, 1]:
		return
	_settings_data["CharacterVariant"] = variant_id
	save_settings_data()

func load_settings_data() -> Dictionary:
	var defaults := default_settings_data()
	defaults["GraphicsPresetRevision"] = GRAPHICS_SETTINGS.PRESET_REVISION
	var path := get_settings_path()
	if not FileAccess.file_exists(path):
		defaults.Graphics = GRAPHICS_SETTINGS.recommended()
		defaults.GraphicsCalibrationPending = true
		return defaults
	var file := FileAccess.open(path, FileAccess.READ)
	if file == null:
		return defaults
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	var saved_revision: int = GRAPHICS_SETTINGS.PRESET_REVISION
	if parsed is Dictionary:
		# Preserve unknown keys and the revision-zero migration for older files.
		defaults.merge(parsed, true)
		saved_revision = int(parsed.get("GraphicsPresetRevision", 0))
	var stored_graphics: Variant = defaults.get("Graphics", {})
	var saved_graphics: Dictionary = stored_graphics if stored_graphics is Dictionary else {}
	var migrated: Dictionary = GRAPHICS_SETTINGS.migrate_saved(saved_graphics, saved_revision)
	defaults["Graphics"] = GRAPHICS_SETTINGS.normalized(migrated)
	defaults["GraphicsPresetRevision"] = GRAPHICS_SETTINGS.PRESET_REVISION
	return defaults

func save_settings_data() -> bool:
	var path := get_settings_path()
	var directory := path.get_base_dir()
	if not DirAccess.dir_exists_absolute(directory):
		if DirAccess.make_dir_recursive_absolute(directory) != OK:
			push_warning("Could not create settings directory: %s" % directory)
			return false
	var temporary := path + ".tmp"
	var file := FileAccess.open(temporary, FileAccess.WRITE)
	if file == null:
		push_warning("Could not save settings to %s" % path)
		return false
	file.store_string(JSON.stringify(_settings_data, "  "))
	file.flush()
	var result := file.get_error()
	file.close()
	if result == OK: result = DirAccess.rename_absolute(temporary, path)
	if result != OK:
		DirAccess.remove_absolute(temporary)
		push_warning("Could not publish settings: %s" % path)
	return result == OK

func apply_settings_data() -> void:
	NorthernMenuStyle.reduced_motion = bool(_settings_data.get("ReduceMenuMotion", false))
	$FPSCounter.set_enabled(bool(_settings_data.get("ShowFPS", false)))
	if _settings_data.get("GraphicsCalibrationPending", false): $GraphicsQuality.restart_recommendation()
	var resolution := parse_resolution(
		str(_settings_data.get("Resolution", "1920x1080"))
	)
	var window_mode := str(
		_settings_data.get("WindowMode", "fullscreen")
	)
	var screen := clampi(
		int(_settings_data.get("Screen", 0)),
		0,
		maxi(DisplayServer.get_screen_count() - 1, 0)
	)
	var vsync_enabled := bool(_settings_data.get("VSync", true))

	var display := {"resolution": resolution, "mode": window_mode, "screen": screen, "vsync": vsync_enabled}
	if DisplayServer.get_name() != "headless" and display != _applied_display:
		if _applied_display.get("screen") != screen: DisplayServer.window_set_current_screen(screen)
		if _applied_display.get("mode") != window_mode or _applied_display.get("resolution") != resolution or _applied_display.get("screen") != screen:
			match window_mode:
				"windowed":
					DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
					DisplayServer.window_set_size(resolution)
				"maximized":
					DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_MAXIMIZED)
				_:
					# Borderless fullscreen always uses the desktop resolution. Switch
					# through a sized window so exclusive fullscreen applies the value
					# selected in the menu, including after a freshly exported build.
					DisplayServer.window_set_mode(DisplayServer.WINDOW_MODE_WINDOWED)
					DisplayServer.window_set_size(resolution)
					DisplayServer.window_set_mode(
						DisplayServer.WINDOW_MODE_EXCLUSIVE_FULLSCREEN
					)
		if _applied_display.get("vsync") != vsync_enabled:
			DisplayServer.window_set_vsync_mode(
				DisplayServer.VSYNC_ENABLED
				if vsync_enabled
				else DisplayServer.VSYNC_DISABLED
			)
	_applied_display = display
	$GraphicsQuality.apply(_settings_data.get("Graphics", {}))

	_mouse_sensitivity_multiplier = clampf(
		float(_settings_data.get("MouseSensitivity", 1.0)),
		0.25,
		2.5
	)
	audio_mix.apply_settings(_settings_data)

func parse_resolution(value: String) -> Vector2i:
	var parts := value.to_lower().split("x")
	if parts.size() != 2:
		return Vector2i(1920, 1080)
	return Vector2i(maxi(int(parts[0]), 640), maxi(int(parts[1]), 360))

func resolution_to_text(value: Vector2i) -> String:
	return "%dx%d" % [value.x, value.y]

func ensure_music_bus() -> void:
	if AudioServer.get_bus_index("Music") >= 0:
		return
	AudioServer.add_bus()
	var music_bus := AudioServer.bus_count - 1
	AudioServer.set_bus_name(music_bus, "Music")
	AudioServer.set_bus_send(music_bus, "Master")

func get_mouse_sensitivity_multiplier() -> float:
	return _mouse_sensitivity_multiplier

func start_standalone_flow(resume_checkpoint: bool = false, morning: String = "") -> void:
	_scene_transition_generation += 1
	var generation := _scene_transition_generation
	BaseGameplayController.save_scope = "solo"
	_transition_in_progress = true
	menu_root.visible = false
	get_tree().paused = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	await show_scene_load_cover()
	if generation != _scene_transition_generation: return

	var change_result := get_tree().change_scene_to_file(
		MECHANICS_TEST_ROOM_SCENE
	)
	if change_result != OK:
		$SceneLoadCover.hide()
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		_transition_in_progress = false
		open_menu(MenuView.MAIN)
		feedback_label.text = "Не удалось открыть базу."
		return

	await get_tree().scene_changed
	if generation != _scene_transition_generation: return
	var gameplay_controller := get_tree().current_scene
	if gameplay_controller != null and gameplay_controller.has_method(
		"start_standalone_game"
	):
		gameplay_controller.call("configure_expedition", resume_checkpoint, morning)
		gameplay_controller.call("start_standalone_game")
		var session_ref: WeakRef = weakref(gameplay_controller)
		gameplay_controller.call("_enter_v3_level")
		# The session owns its coroutine and can be freed during disconnection.
		# Autoload must not await a completion signal from that dead coroutine.
		while generation == _scene_transition_generation:
			var session = session_ref.get_ref()
			if session == null or not session.is_loading_world(): break
			await get_tree().process_frame
	if generation != _scene_transition_generation: return
	_transition_in_progress = false

func abort_scene_load(reason: String) -> void:
	# Stop construction before a suspended job can attach its scene in
	# the same frame as the deferred return to the menu.
	var scene := get_tree().current_scene
	if scene != null and scene.has_method("cancel_world_load"):
		scene.call("cancel_world_load")
	# Failure/disconnection can interrupt the ordinary transition input lock.
	_scene_transition_generation += 1
	_transition_in_progress = false
	return_to_main_menu(reason, false)

func ensure_network_scene() -> bool:
	var current_scene := get_tree().current_scene
	if (
		current_scene != null
		and current_scene.scene_file_path == MECHANICS_TEST_ROOM_SCENE
	):
		# A running standalone world or previous Steam session must not be reused.
		if get_tree().get_first_node_in_group("local_player") == null:
			return true

	menu_root.visible = false
	get_tree().paused = false
	await show_scene_load_cover()
	var change_result := get_tree().change_scene_to_file(
		MECHANICS_TEST_ROOM_SCENE
	)
	if change_result != OK:
		$SceneLoadCover.hide()
		Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
		return false

	await get_tree().scene_changed
	await release_scene_load_cover()
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	return true

func show_scene_load_cover() -> void:
	$SceneLoadCover.show()
	Input.mouse_mode = Input.MOUSE_MODE_HIDDEN
	# Draw while the old scene still exists. Autoload survives the empty scene frame.
	if DisplayServer.get_name() == "headless": await get_tree().process_frame
	else: await RenderingServer.frame_post_draw

func release_scene_load_cover() -> void:
	if not $SceneLoadCover.visible: return
	# The new loading screen/cabin has entered and rendered before this is removed.
	await get_tree().process_frame
	if DisplayServer.get_name() != "headless": await RenderingServer.frame_post_draw
	$SceneLoadCover.hide()

func return_to_main_menu(reason: String = "", _save_before_exit: bool = true) -> void:
	if _transition_in_progress:
		return
	_transition_in_progress = true
	menu_root.visible = false
	get_tree().paused = false
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

	if SteamNetwork.has_active_session():
		SteamNetwork.leave_session(reason)
		return
	call_deferred("_finish_return_to_main_menu", reason)

func manual_save() -> void:
	var base := get_tree().get_first_node_in_group("base_gameplay_controller") as BaseGameplayController
	if base == null or not multiplayer.is_server():
		feedback_label.text = "Сохранение доступно хосту на базе."
		return
	if not base.can_manual_save():
		feedback_label.text = "Ручная запись уже использована сегодня. Следующая — после сна." if base.manual_save_day == base.day_index else "Сейчас сохранить нельзя. Дождитесь окончания перехода."
		main_panel.refresh()
		return
	feedback_label.text = "Экспедиция сохранена." if base.save_progress_authoritative(false, "manual") else "Не удалось сохранить экспедицию. Предыдущая запись сохранена."
	main_panel.refresh()

func _finish_return_to_main_menu(reason: String) -> void:
	var current_scene := get_tree().current_scene
	if current_scene != null and not current_scene.is_in_group("main_menu"):
		var main_scene := MAIN_MENU_SCENE
		if not main_scene.is_empty():
			var change_result := get_tree().change_scene_to_file(main_scene)
			if change_result == OK:
				await get_tree().scene_changed

	_transition_in_progress = false
	force_close_menu()
	current_scene = get_tree().current_scene
	if current_scene != null and current_scene.has_method("show_status"):
		current_scene.call("show_status", reason)

func get_localized_state_message(
	state: SteamNetworkService.SessionState,
	fallback: String
) -> String:
	match state:
		SteamNetworkService.SessionState.STARTING_STEAM:
			return "Запускаем Steam..."
		SteamNetworkService.SessionState.STEAM_UNAVAILABLE:
			return "Steam недоступен: %s" % fallback
		SteamNetworkService.SessionState.READY:
			return "Steam подключён. Можно создать лобби."
		SteamNetworkService.SessionState.CREATING_LOBBY:
			return "Создаём Steam-лобби..."
		SteamNetworkService.SessionState.JOINING_LOBBY:
			return "Входим в Steam-лобби..."
		SteamNetworkService.SessionState.HOSTING:
			return "Лобби готово. Передайте Lobby ID другу."
		SteamNetworkService.SessionState.CONNECTING:
			return "Подключаемся к хосту через Steam..."
		SteamNetworkService.SessionState.CONNECTED:
			return "Подключено к хосту через Steam."
		SteamNetworkService.SessionState.LEAVING:
			return "Покидаем Steam-лобби..."
	return fallback

func default_settings_data() -> Dictionary:
	var defaults := {
		"Resolution": "1920x1080",
		"WindowMode": "fullscreen",
		"Screen": 0,
		"VSync": true,
		"ShowFPS": false,
		"ReduceMenuMotion": false,
		"MasterVolume": 80.0,
		"MusicVolume": 70.0,
		"EffectsVolume": 100.0,
		"WeaponsVolume": 100.0,
		"VehiclesVolume": 100.0,
		"MachineryVolume": 100.0,
		"AmbienceVolume": 100.0,
		"BreathingVolume": 100.0,
		"RoomReverb": 50.0,
		"MouseSensitivity": 1.0,
		"CharacterVariant": 0,
		"DisplayCalibrationVersion": 0,
	}
	# Virtual Apple displays can be much larger than the requested window.
	# Set first-run defaults only. Existing player settings still take precedence.
	if DisplayServer.get_name() != "headless" and GRAPHICS_SETTINGS.virtual_apple_gpu():
		defaults.Resolution = "1280x720"
		defaults.WindowMode = "windowed"
	return defaults


func is_display_calibration_open() -> bool:
	return is_instance_valid(_display_calibration)


func needs_display_calibration() -> bool:
	var version: Variant = _settings_data.get("DisplayCalibrationVersion", 0)
	return not ((version is int or version is float) and int(version) >= 1)


func open_display_calibration(first_launch := false, callback: Callable = Callable()) -> void:
	if is_display_calibration_open() or is_instance_valid(dialog) or _feedback_capture_busy: return
	var previous_focus := get_viewport().gui_get_focus_owner()
	var previous_mouse := Input.mouse_mode
	var previous_focus_behavior := menu_root.focus_behavior_recursive
	var previous_mouse_behavior := menu_root.mouse_behavior_recursive
	menu_root.focus_behavior_recursive = Control.FOCUS_BEHAVIOR_DISABLED
	menu_root.mouse_behavior_recursive = Control.MOUSE_BEHAVIOR_DISABLED
	Input.mouse_mode = Input.MOUSE_MODE_VISIBLE
	var console := get_node_or_null("/root/DeveloperConsole")
	if console != null and console.opened: console.set_open(false)
	var view = DISPLAY_CALIBRATION.instantiate()
	_display_calibration = view
	add_child(view)
	view.configure(self, _settings_data.get("Graphics", {}), first_launch)
	view.finished.connect(func(accepted: bool):
		_display_calibration = null
		menu_root.focus_behavior_recursive = previous_focus_behavior
		menu_root.mouse_behavior_recursive = previous_mouse_behavior
		Input.mouse_mode = previous_mouse
		if is_instance_valid(previous_focus) and previous_focus.is_visible_in_tree(): previous_focus.grab_focus()
		if callback.is_valid(): callback.call(accepted)
	)


func commit_display_calibration(values: Dictionary) -> bool:
	var previous := _settings_data.duplicate(true)
	var graphics := GRAPHICS_SETTINGS.normalized(_settings_data.get("Graphics", {}))
	var calibrated := GRAPHICS_SETTINGS.normalized(values)
	for key in ["DisplayWhitePoint", "DisplayBlackPoint", "Gamma", "HUDMargin"]:
		graphics[key] = calibrated[key]
	_settings_data.Graphics = graphics
	_settings_data.DisplayCalibrationVersion = 1
	if not save_settings_data():
		_settings_data = previous
		return false
	$GraphicsQuality.apply(graphics)
	return true
