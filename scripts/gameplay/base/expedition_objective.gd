extends RefCounted
## Read-only journal projection. No saved state or progression decisions live here.

static func describe(state: BaseGameplayController) -> Dictionary:
	var tasks: Array[Dictionary] = []
	var title := ""
	var note := ""
	var description := ""
	if state.day_index == BaseGameplayController.CONTAINMENT_DAY_INDEX:
		var entered := bool(state.containment.get("level3", false))
		var cleared := bool(state.containment.get("fault", false)) or bool(state.containment.get("resolved", false))
		title = "Зачистить уровень 4" if entered else "Обследовать уровень 4"
		tasks.append({"done": entered, "text": "Спуститься на уровень 4"})
		if entered: tasks.append({"done": cleared, "text": "Зачистить уровень"})
		if cleared:
			tasks.append({"done": bool(state.containment.get("resolved", false)), "text": "Восстановить питание"})
			if state.containment.get("fault", false): note = "Сбой питания: выключите и включите главный щит."
	elif state.day_index == BaseGameplayController.EXPEDITION_DAY_INDEX:
		var preparation := state.get_winch_preparation()
		title = "Перед следующим спуском"
		tasks.append({"done": bool(preparation.get("inspected", false)), "text": "Спуститься на уровень 5 и осмотреть пульт лебёдки"})
		if preparation.get("inspected", false):
			tasks.append({"done": bool(preparation.get("pin_removed", false)), "text": "Убрать стопорный штифт у барабана"})
			if not preparation.get("brake_armed", false): note = "Транспортный стопор удерживает механизм рядом с барабаном в машинном отделении."
		if preparation.get("pin_removed", false):
			tasks.append({"done": bool(preparation.get("brake_armed", false)), "text": "Перевести рычаг в рабочее положение"})
		if preparation.get("brake_armed", false):
			tasks.append({"done": state.is_winch_prepared(), "text": "Проверить механизм с пульта"})
			if preparation.get("testing", false): note = "Механизм проходит пробный цикл; проём клети должен оставаться свободным."
	elif state.day_index >= BaseGameplayController.CAVE_DAY_INDEX:
		title = "За последним уровнем"
		var visited := bool(state.containment.get("cave_visited", false))
		var found := bool(state.containment.get("cave_hives_found", false))
		var cleared := state.are_cave_hives_destroyed()
		var exited := cleared and bool(state.containment.get("cave_exited", false))
		tasks.append({"done": visited, "text": "Найти продолжение шахты под комплексом"})
		description = "Лебёдка ведёт глубже лаборатории — что осталось внизу, пока неизвестно."
		if visited or found:
			tasks.append({"done": found, "text": "Исследовать пещеру"})
		if found:
			title = "В глубине"
			description = "В конце пещеры обнаружены три улья. Нужно уничтожить их, прежде чем покинуть это место."
			var crafted := int(state.maintenance.get("flamethrower_crafting",{}).get("crafted",0))
			if not cleared or crafted > 0:
				tasks.append({"done": crafted > 0, "text": "Собрать огнемёт"})
			if not cleared:
				description += " Схему сборки можно рассмотреть на столе в комнате снаряжения уровня 0."
			tasks.append({"done": cleared, "text": "Уничтожить ульи (%d/3)" % state.get_destroyed_cave_hive_count()})
		if cleared:
			title = "Наружу"
			description = "Ульи уничтожены. Осталось найти выход из пещеры."
			tasks.append({"done": exited, "text": "Выйти наружу"})
		if exited:
			title = "По ту сторону"
			description = "Три улья уничтожены. Вы выбрались наружу."
			note = "Глава завершена. Можно продолжить исследование базы. Новых заданий в этой версии пока нет."
	if state.day_index < BaseGameplayController.CAVE_DAY_INDEX and not tasks.is_empty() and tasks.all(func(task): return task.done):
		note = "Вернуться на базу и отдохнуть."
	return {"title": title, "tasks": tasks, "note": note, "description": description}
