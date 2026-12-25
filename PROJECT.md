> **Update, 1 Dec 2026:** PixelBone **v0.9.1** adds optional **Binding+** (PB-081): surface-distance binding, small-region integrity, smoothing, Lock geometry. Off by default, written on top of 0.9.0 (new `pixrig/bind_ext.lua`), tested with `texlua`/mocks, **not yet run in Aseprite**. See [RELEASE_0.9.1.md](RELEASE_0.9.1.md).

> **Update, 30 Nov 2026:** PixelBone **v0.9.0** adds **Import 3D animation (GLB)** (PB-070): a GLB skeleton animation is projected through an adjustable camera (Yaw/Pitch/Roll/Flip/Scale) and retargeted onto the 2D rig as a new animation. Written and tested with `texlua` logic tests and mock harnesses, **not yet run in Aseprite**. See [RELEASE_0.9.0.md](RELEASE_0.9.0.md). Data format `sprite.data.pixrig` is unchanged.

> **Update, 27 Nov 2026:** PixelBone **v0.8.1** fixes `nil T` crashes on IK bone Move/Rotate, brings IK chain length (1–8) to the top of Bone controls, and removes Classic UI at the user's request. See [RELEASE_0.8.1.md](RELEASE_0.8.1.md). The v0.8.0 Assembly Pose, Bone Inspector and layered artwork remain; historical notes are retained. Data format `sprite.data.pixrig` is unchanged.

---

# PixRig — паспорт проекта (для передачи в другой чат)

**Что это.** Расширение для Aseprite (Lua): 2D-скелет (кости) → «кожа» (силуэт из капсул) → экспорт слоями и кадрами в спрайт. Задача проекта: конкурировать с расширением Bonebase (itch.io, IceMaan), повторяя его *функции* (но не код, не ассеты, не интерфейс — лицензия запрещает копирование) и добавляя своё. Рабочее название «PixRig».

**Конечная цель.** Импорт 3D-анимации (GLB/glTF/BVH, риг Mixamo) → ретаргет на 2D-скелет → пиксельная анимация. Отложенная фишка: «умные кости» как в Moho (художник рисует крайние позы, угол кости ведёт деформацию пикселей).

## Статус (версия 0.6.0)
| Этап | Что | Статус |
|---|---|---|
| 1 | Холст с костями: Create/Edit/Link/Delete, зеркало, Undo/Redo, хранение в `sprite.data` | работает (проверено) |
| 2 | Радиусы суставов, кожа, группы с цветом, контур, экспорт слоями (группа `PixRig`) | работает (проверено) |
| 3 | Анимация: инструменты Pose/Move, ключи, интерполяция linear/step, окно Timeline, Play, Copy/Paste pose, экспорт всех кадров + тег + длительность | проверено пользователем (на 0.3.1, «всё прошло хорошо») |
| 3.5 | Paint Sheet (редактируемый референс из капсул в группе `PixRig Paint Sheet`) + Auto Bone Binding (рисунок привязывается к ближайшей кости и жёстко двигается; слои `[artwork]` при экспорте) — модули `paint.lua`, `binding.lua`, добавлены в 0.4.x другим ассистентом | работает по словам пользователя; детально мной не проверялось |
| 3.6 | 0.4.2: рисунок рендерится обратным отображением (без дыр). 0.4.3: предпросмотр рисунка на холсте в режимах Pose/IK/Move (галочка Show artwork, кнопка Refresh artwork), инструмент IK | написано, ждёт проверки |
| 3.7 | 0.5.0: смещение (dx, dy) у любой кости в позе (Move тянет кость с детьми, Shift = весь персонаж); интерфейс на вкладках Rig / Skin / Pose / Export (самодельные из кнопок, если нет Dialog:tab) | написано, ждёт проверки |
| 4 | IK как в Blender (0.6.0): кость-контроллер без кожи (группа 0), IK-связка {tip, target, chain 1…8, influence 0…1, bend, enabled}; цепочка 1 кость = «смотреть на цель», 2 = аналитически со стороной сгиба, 3+ = FABRIK; вкладка IK, кнопка Add controller (создаёт помощницу-кость у кисти/стопы, с зеркалом — парную), кольцо IK-инструмента двигает контроллер; быстрый IK без связки пишет FK-ключи. Решение считается внутри `Rig:pose` (экспорт, превью и привязка рисунка получают его сами). Осталось: ключуемое influence (FK/IK по кадрам), полюс-кость, линия земли | написано, ждёт проверки |
| 5 | Импорт GLB + ретаргет Mixamo (0.9.0, PB-070): парсер GLB, ресэмплинг, FK, камера Yaw/Pitch/Roll/Flip/Scale, автосопоставление костей, окно PixRig Import с превью, импорт как новая анимация | написано, тесты логики и моки проходят; **в Aseprite не проверено** |
| 5b | BVH, порядок слоёв при развороте (глубина `z` уже возвращается), отметка кадров, привязка стоп к земле, пакет из 8 направлений | план |
| 6 | Onion skin, библиотеки ригов/поз, шаблоны скелетов, «выпуклости» (радиус вдоль кости), порядок групп | план |

## Среда пользователя и ограничения
- Aseprite **1.3-rc4-dev** на рабочем компе (там всё проверялось), более новая версия — дома. Windows. Общение по-русски; присылает скриншоты.
- У ассистента нет Aseprite. Зато есть `texlua` (Lua 5.3 из TeX Live): им запускаются `texlua tests/test_rig.lua` (логика) и `texlua tests/harness_ui.lua` (окно PixRig на макете API Aseprite с имитацией кликов и перетаскиваний; `NATIVE_TABS=1` — режим с Dialog:tab). Синтаксис: `texluac -p`. В самом Aseprite каждую правку проверяет пользователь.

## Структура репозитория
- `pixrig/rig.lua` — модель (кости, радиусы, группы, зеркало, анимации, FK-поза). Чистый Lua, без API Aseprite.
- `pixrig/skin.lua` — растеризация кожи (капсулы с радиусами, контур). Чистый Lua.
- `pixrig/export.lua` — запись в спрайт: `export` (одна поза), `exportAnimation` (все кадры).
- `pixrig/paint.lua`, `pixrig/binding.lua` — Paint Sheet и привязка рисунка к костям.
- `pixrig/vmath.lua`, `pixrig/glb.lua`, `pixrig/clip.lua`, `pixrig/retarget.lua` — импорт 3D (0.9.0): математика, парсер GLB, ресэмплинг + FK, проекция/ретаргет/автосопоставление. Чистый Lua, без API Aseprite.
- `pixrig/ui_import.lua` — плавающие окна «PixRig Import» и «Bone mapping»; чтение файла (`io.open "rb"`) только здесь.
- `pixrig/ui.lua` — два диалога: основной (холст, инструменты, Rig/Skin) и «PixRig Timeline».
- `pixrig/store.lua`, `json.lua`, `view.lua` — сохранение в `sprite.data` (ключ `pixrig`, JSON), мини-JSON, зум/пан.
- `entry.lua` — регистрация команды File > PixRig... (с показом полной ошибки через `app.alert`).
- `build.py` — склеивает всё в один `dist/main.lua` и пакует `.aseprite-extension`. **Только бандл** (см. ниже).
- `tests/` — `test_rig.lua`, `test_assembly.lua`, `test_art_layers.lua`, `test_templates.lua`, `test_import.lua` (GLB/clip/retarget), `harness_*.lua` (окна на моках Aseprite; `harness_import.lua` — окно импорта), `glb_fixture.lua` (тестовый GLB). `PROJECT.md` — этот файл.

Сборка: `python3 build.py` → `dist/pixrig-<версия>.aseprite-extension`. Установка: Preferences > Extensions > Add Extension (старую версию сначала Uninstall там же), затем перезапуск. Файл `.aseprite-extension` и распакованные исходники **не** класть в папку `extensions`.

## Модель данных (в `sprite.data`)
- Кость: `id, name, parent(0=корень), connected, ax,ay (голова), bx,by (хвост), ra,rb (радиусы), group(0=вспомогательная), mirrorOf`. Координаты в пикселях спрайта, центры пикселей n+0.5.
- Группы кожи: `{id,name,color}`; активная группа получает новые кости. Контур: `none|pixel` + цвет.
- IK-связки: `rig.iks = [{id,name,tip,target,chain,influence,bend,enabled}]` (сохраняются в sprite.data, входят в undo-снимок). Удаление кости убирает её связки.
- Анимации: `{id,name,frames,fps,interp,keys}`, `keys["<boneId>"]["<frame>"] = {rot (градусы вокруг головы), dx, dy (смещение кости, дети следуют; у корня — весь персонаж)}`. Ключи JSON-объектов — строки. Поза = FK от rest-позы (кость вращается вокруг своей rest-головы, затем несёт её родитель).
- `rig.rev` растёт при любой правке (кэш превью кожи).

## Что выяснено про Aseprite 1.3-rc4-dev (важно)
- `require()` не находит модули расширения → всё собирается в один `main.lua`, `require` внутри бандла подменён.
- `Dialog:tab` отсутствует → есть запасной вариант: секции-разделители.
- Виджет с параметром `label=` занимает отдельную строку; для компактности подписи делаем отдельными `dlg:label`.
- Консоль показывает только первую строку ошибки → полный текст через `xpcall` + `app.alert`.
- Работают: `Dialog:canvas` (мышь, колесо), `GraphicsContext`, `dlg.bounds`, `sprite.data`, `sprite:newGroup/newLayer/newCel`, экспорт слоями.
- Версия 0.3.0 падала при открытии File > PixRig (нативный null-deref в aseprite.exe, не ошибка Lua). В 0.3.1 окно Timeline открывается отдельной кнопкой «Timeline...», убраны `onkeydown` и `dlg.bounds`; после этого открытие работает. Что именно из этого роняло — не выяснено. Позже в 0.4.x исправлен вылет при создании новой группы костей (другим ассистентом).
- Горячие клавиши (`onkeydown`) в 0.3.1+ отключены; не проверены.

## Решения
- Расширение, а не свой редактор и не форк (PhotoCraft/Pixelorama отвергнуты как избыточные).
- Копируем возможности Bonebase, не код; «киллер-фича» (умные кости) отложена, сначала паритет по функциям.
- Экспорт перестраивает только группу `PixRig` (слои заблокированы), пользовательские слои не трогаются; нужен RGB-режим.

## Как продолжить в новом чате
Приложить `pixrig-<версия>-src.zip` и этот файл, описать, что проверено; ассистенту — не заглядывать в код Bonebase, сразу просить пользователя проверить новую версию скриншотами. Следующий шаг: IK, затем импорт GLB/BVH. Примечание: в архиве 0.4.1 от другого ассистента `ui.lua` был обрезан, а его хвост лежал в `entry.lua`; в этой копии разбивка исправлена (бандл тот же с точностью до пустой строки).

## Импорт 3D (0.9.0): договорённости
- Камера: мир как в glTF (Y вверх, персонаж смотрит в +Z, его левая сторона +X); порядок Yaw → Pitch → Roll, экран x = x, y = −y. Yaw 0 = Front, +90 = Right profile, −90 = Left profile, ±180 = Back. Клип нормализован: рост персонажа = 1.0 (голова → самая дальняя стопа в первом кадре, либо rest-поза).
- Ретаргет: `rot = угол цели − rest-угол − угол родителя − assembly` (как в инструменте Rotate); углы разворачиваются во времени, чтобы линейная интерполяция не крутила кость длинным путём; корень получает dx, dy от таза относительно первого кадра диапазона.
- Автосопоставление: стороны определяются по виду из камеры (rig `_L` слева на экране ↔ Right у Mixamo при Yaw 0); в профиле решает имя.
- Импорт только добавляет запись в `rig.anims`, `pushUndo` до изменения.
- Не проверено в Aseprite: `Dialog:slider`, `Dialog:file`, `Timer` в окне импорта. Реальный Mixamo-GLB из Blender тестами не прогонялся.
- Среда ассистента: есть `texlua` (Lua 5.3), поэтому логика и моки запускаются; харнессы, читающие `dist/main.lua`, требуют `python3 build.py`.
