# Orc roadmap

Ціль: зробити Orc голосовим live-асистентом для macOS, який не блокує флов, а:
- слухає голосом;
- вирішує, що зробити одразу, а що делегувати воркеру;
- ставить таски Codex / Gemini / Claude;
- відкриває та фокусить апки;
- складає результати в inbox;
- озвучує тільки непрочитані результати;
- лишає dashboard як ручний бекофіс і control plane.

## Перевірити поточний стан

- [x] Є dashboard: chat + tasks + apps
	- REVIEW READY: floating panel already has chat pane + task board + apps panel in one dashboard
	- MANUAL TEST: відкрий Orc panel і перевір що є chat/composer, task board, apps list
- [x] Є built-in apps: clipboard, active apps, music, image minifier, downloader
	- REVIEW READY: built-in mini apps уже є в model + UI routing
	- MANUAL TEST: відкрий Apps і перевір `Clipboard History`, `Active Apps`, `Music`, `Image Minifier`, `Video Downloader`
- [x] Є hotkey + floating panel
	- REVIEW READY: global hotkey + floating panel controller уже підключені
	- MANUAL TEST: натисни Control-Option-Space і перевір toggle panel
- [---] Є voice input як dictation, але ще не live loop
	- REVIEW READY: `DictationService` already exists; це dictation input, не live voice loop
	- MANUAL TEST: натисни mic у composer і перевір що transcript підставляється в draft
        - Протестив - прцює нестабільно, інколи вилітає, працює тільки англійська, коли натискаю стоп, текст зникає
- [---] Є orchestrator manager через CLI
	- REVIEW READY: external orchestrator manager call already wired for Gemini CLI, with settings fields for worker/model/provider
	- MANUAL TEST: у settings перевір `Orchestrator manager`, `Orchestrator model`, `Orchestrator provider`, потім дай простий chat/task prompt
    --- не працбє, всі запити  йдуть в таски одразу, ніхто зі мною в чаті не говорить
	- IN PROGRESS: parser-based routing removed; regular chat input now goes straight into LLM orchestrator path instead of local worker/model parser
	- IN PROGRESS: GUI-launched app now injects CLI PATH/env so `codex` / `claude` / `gemini` can find `node` and other runtime deps
- [---] Є worker execution для Codex / Gemini / Claude
	- REVIEW READY: `WorkerSession` already starts all three CLIs via `Process`
	- IN PROGRESS: worker processes now run with explicit PATH/NVM env instead of relying on broken app bundle shell env
	- MANUAL TEST: запусти по одній простій task для `Codex`, `Gemini`, `Claude`
- [ ] Є task memory і review status
	- REVIEW READY: tasks already persist `review` status and `orchestratorMemory`
	- MANUAL TEST: дочекайся completed task і перевір status `review`, потім глянь task memory в settings
- [ ] Нема inbox для результатів
- [ ] Нема read / unread / spoken state
- [ ] Нема speech output
- [ ] Нема instant action router окремо від task router
- [ ] Нема persistent live manager session
- [ ] Нема compact Siri-like voice HUD

## Принципи

- Кожен пункт має робитися за один захід.
- Кожен пункт має мати видимий результат в UI або в поведінці.
- Кожен пункт має бути окремо тестований руками.
- Спочатку voice backend + inbox, потім live UX polish.
- Dashboard лишається джерелом правди для агента і для ручного контролю.

## P0 — dashboard як backend для голосового агента

### Inbox foundation
- [ ] Додати `InboxItem` model
	- DoD: є тип для result / question / failure / info

- [ ] Persist `inboxItems` у `PersistedState`
	- DoD: inbox не губиться після restart

- [ ] Створювати inbox item коли task переходить у `review`
	- DoD: кожен completed worker result з'являється в inbox

- [ ] Створювати inbox item коли task падає в `failed`
	- DoD: failure видно не тільки в chat/task log

- [ ] Створювати inbox item коли worker задає question / blocked
	- DoD: питання від воркера видно окремо в inbox

- [ ] Додати поля `isRead`, `readAt`, `spokenAt`
	- DoD: можна відрізнити new / read / spoken

### Inbox UI
- [ ] Додати `Inbox` section у праву панель
	- DoD: в panel є Tasks / Apps / Inbox

- [ ] Додати unread badge у header
	- DoD: count видно завжди

- [ ] Додати unread badge у menu bar
	- DoD: можна побачити нові результати без відкриття panel

- [ ] Додати actions: mark read / unread / clear read
	- DoD: inbox керується руками без чату

- [ ] Додати фільтри: all / unread / failures / questions
	- DoD: легко знайти важливе

## P0.5 — розділити instant actions і delegated tasks

- [ ] Ввести `UserIntent` / `AgentIntent` model
	- DoD: intents покривають answer / task / open app / focus app / close app / ask user / speak

- [ ] Винести `ActionRouter` для негайних дій
	- DoD: simple action не створює task

- [ ] Підключити open/focus app route через `NSWorkspace`
	- DoD: текстова команда може відкрити app

- [ ] Підключити focus/close/sleep/resume для `ActiveAppsService`
	- DoD: existing active apps app стає backend-ом для agent actions

- [ ] Додати confirm flow для destructive actions
	- DoD: close/terminate не робиться мовчки

- [ ] Позначати в chat/inbox: `done now` vs `delegated`
	- DoD: user бачить різницю між action і task

## P0.7 — runtime mini apps без rebuild/relaunch

Ціль: нові прості mini app-и мають з'являтися в Orc без зміни Swift-коду, без `swift build`, без перезапуску app.

Рішення: runtime layer має бути 3-рівневий, не один.
- `builtIn native apps` — для voice HUD, active apps, deep macOS integrations, low-level native UX
- `declarative runtime apps` — для простих utility / form / prompt / shortcut app-ів
- `runtime web apps` — для серйозних app-ів з rich UI, preview, canvas, streaming, agent integrations

Обмеження:
- не намагатися роздути JSON schema до рівня "повноцінний дизайнер / website builder / IDE"
- не переносити всі built-in app-и в runtime автоматично
- прості built-in app-и можна переносити пізніше вибірково, але native app-и мають лишитися для macOS-specific сценаріїв

### Architecture split
- [ ] Ввести 2 класи mini app-ів: `builtIn` і `runtime`
	- DoD: built-in apps лишаються як зараз, runtime apps можна завантажувати з диска

- [ ] Додати `MiniAppSource` / `RuntimeMiniAppManifest`
	- DoD: manifest описує `id`, `kind`, `name`, `icon`, `layout`, `actions`

- [ ] Додати runtime apps directory у app support
	- DoD: Orc читає manifests з окремої папки поза repo

- [ ] Додати loader для runtime manifests
	- DoD: app читає валідні manifests при старті

- [ ] Додати merge built-in + runtime mini apps у єдиний список
	- DoD: runtime apps показуються в тому самому Apps panel

### Live reload
- [ ] Додати manual `Reload Apps` action
	- DoD: можна оновити runtime apps без relaunch

- [ ] Додати file watcher на runtime apps directory
	- DoD: новий manifest автоматично додає app в UI

- [ ] Додати safe reload при битому manifest
	- DoD: один поганий файл не ламає весь apps list

### Host UI
- [ ] Зробити `RuntimeMiniAppHostView`
	- DoD: один host view рендерить runtime app по manifest

- [ ] Підтримати базові layout blocks: `stack`, `group`, `text`, `input`, `textarea`, `button`, `list`
	- DoD: можна зібрати просту utility app без Swift-коду

- [ ] Підтримати local state fields
	- DoD: input values живуть у runtime app session

- [ ] Підтримати persisted local state для notes/scratchpad типу apps
	- DoD: app може зберігати дані між перезапусками

### Runtime actions
- [ ] Ввести `RuntimeActionRunner`
	- DoD: кнопки й submit actions виконуються без спеціального Swift view

- [ ] Підтримати actions: `submitTask`, `appendTask`, `copyToClipboard`, `openURL`, `openApp`, `revealPath`
	- DoD: більшість корисних utility apps можна зробити декларативно

- [ ] Підтримати action `runPromptTemplate`
	- DoD: runtime app може бути просто smart prompt shell

- [ ] Підтримати action `callBuiltInTool`
	- DoD: runtime apps можуть перевикористовувати вже існуючі можливості Orc

### Safety and UX
- [ ] Додати validation errors UI для runtime manifests
	- DoD: user бачить чому app не завантажилась

- [ ] Додати `source` badge для runtime apps
	- DoD: видно які apps built-in, а які generated/runtime

- [ ] Додати `duplicate id` protection
	- DoD: runtime app не може зламати built-in app таким самим id

- [ ] Додати 3 starter manifests: `scratchpad`, `quick launcher`, `prompt form`
	- DoD: є готові приклади для ручного тесту і для агентів

### Agent workflow
- [ ] Додати worker prompt contract для runtime app generation
	- DoD: агент знає куди писати manifest і які schema rules дозволені

- [ ] Додати окремий route: `create runtime mini app`
	- DoD: не кожен app request іде в native SwiftUI task

- [ ] Додати fallback rule: якщо runtime schema не вистачає, тоді тільки native app task
	- DoD: складні apps все ще можна будувати як built-in

### Scope guard для declarative runtime
- [ ] Зафіксувати ceiling для JSON runtime schema
	- DoD: є явне правило, що declarative runtime = forms, text, buttons, small tools, а не complex design apps

- [ ] Не додавати десятки ad-hoc actions без архітектурної причини
	- DoD: кожен новий action проходить перевірку "це utility-level чи вже треба web runtime"

- [ ] Окремо описати критерії переходу з declarative runtime у web runtime
	- DoD: якщо app потребує canvas / preview / custom interactions / streaming UI / complex state, вона автоматично йде в web runtime

## P0.8 — runtime web apps inside Swift shell

Ціль: дати агентам можливість створювати серйозні app-и без rebuild/relaunch через `WKWebView`, не перетворюючи Swift-код на bottleneck.

### Architecture
- [ ] Ввести `runtimeWebApp` як окремий source/kind
	- DoD: Orc розрізняє declarative runtime app і web runtime app

- [ ] Додати `RuntimeWebAppManifest`
	- DoD: manifest описує `id`, `name`, `icon`, `entry`, `permissions`, `bridge`, `projectPath`

- [ ] Додати app folder contract замість одного JSON
	- DoD: web runtime app = папка з `manifest.json`, `index.html`, `main.js`, `styles.css`, assets

- [ ] Додати loader для runtime web app folders
	- DoD: Orc читає кілька app folders і показує їх у тому самому Apps panel

- [ ] Додати merge builtIn + declarative runtime + web runtime в єдиний список
	- DoD: усі app-и доступні з одного Apps flow

### Web host
- [ ] Зробити `RuntimeWebAppHostView` на `WKWebView`
	- DoD: app рендериться локально в webview без окремого сервера

- [ ] Підтримати live reload web assets
	- DoD: зміна `html/css/js` підтягується без relaunch

- [ ] Додати isolated storage/state для кожної web app
	- DoD: local state і cache ізольовані по app id

- [ ] Додати safe error screen для broken web app
	- DoD: зламана web app не валить весь Apps panel

### Orc bridge
- [ ] Спроєктувати JS ↔ Swift bridge
	- DoD: web app може викликати Orc methods через чіткий API contract

- [ ] Підтримати bridge methods для task flow
	- DoD: `createTask`, `appendTask`, `listTasks`, `getTask`, `subscribeTask`

- [ ] Підтримати bridge methods для app/runtime tools
	- DoD: `copyToClipboard`, `openURL`, `openApp`, `revealPath`, `reloadApps`

- [ ] Підтримати bridge methods для worker integrations
	- DoD: web app може запускати Orc-managed Codex/Gemini/Claude flows через Orc, а не напряму

- [ ] Підтримати event stream з Orc у web app
	- DoD: web app може отримувати task status / output / inbox updates / progress events

### System and backend bridge
- [ ] Додати bridge method для запуску terminal command через Orc backend
	- DoD: web app не запускає shell напряму, а просить Orc виконати дозволену команду
	- REVIEW READY: runtime web bridge now has `runTerminalCommand`, який стартує Orc-managed terminal session замість прямого shell доступу з web app

- [ ] Ввести `terminal session` model для web apps
	- DoD: web app може стартувати, читати output, стопати, resume-ити контрольовану terminal session
	- REVIEW READY: додані `startTerminalSession`, `listTerminalSessions`, `readTerminalSession`, `sendTerminalInput`, `stopTerminalSession`
	- REVIEW READY: bridge responses тепер повертають не тільки `ok`, а ще `status` + `message`; для terminal sessions дивись `session.status`
	- MANUAL TEST: відкрий runtime app `Terminal Bridge`, натисни `Run pwd` або `Run ls`, потім `Poll output`; далі `Run sleep 20` і `Stop session`

- [ ] Додати permission layer для terminal access
	- DoD: не кожна web app може запускати команди; shell access окремо дозволяється
	- REVIEW READY: shell bridge methods вимагають explicit `terminal` permission у `manifest.json`

- [ ] Додати bridge methods для Codex/Claude/Gemini CLI sessions
	- DoD: web app може стартувати worker/session через Orc, а не через свій shell hack

- [ ] Додати bridge methods для API-backed model calls
	- DoD: web app може йти або через local CLI backend, або через Orc API wrapper

- [ ] Ввести unified `backend capability` contract
	- DoD: web app просить capability типу `task`, `workerSession`, `terminal`, `modelCall`, а Orc вирішує як це виконати

- [ ] Додати streaming output channel у web app
	- DoD: web app може показувати live output від terminal / worker / model session

### React/web stack contract
- [ ] Зафіксувати supported web runtime stack
	- DoD: є дефолтний path `React + Tailwind + Vite`, але Orc хостить built output, а не dev server

- [ ] Додати `source/` vs `dist/` contract для runtime web app folders
	- DoD: app може містити source stack, але Orc читає тільки built entrypoint

- [ ] Додати optional build metadata у manifest
	- DoD: Orc знає чи app built already, де entry, який stack використано

- [ ] Додати starter template contract для React runtime web app
	- DoD: агент знає як створити app на нормальному modern web stack без ручних здогадок

### Versioning and rollback
- [ ] Ввести app snapshot/history model для runtime apps
	- DoD: зміни manifest/web app files можна подивитися і відкотити

- [ ] Додати auto snapshot before agent-written edits
	- DoD: перед змінами від воркера Orc зберігає попередню версію app

- [ ] Додати `restore previous version` flow
	- DoD: runtime app можна відкотити без ручного filesystem surgery

- [ ] Додати diff view / changed files summary для runtime apps
	- DoD: видно що саме агент змінив у web/runtime app

- [ ] Додати policy для cleanup test apps
	- DoD: demo/test runtime apps можна безпечно видаляти або архівувати

### Permissions and safety
- [ ] Ввести permission model для web runtime apps
	- DoD: app явно запитує доступ до clipboard / openURL / openApp / tasks / worker bridge
	- REVIEW READY: current bridge already gates task/clipboard/openURL/reloadApps/terminal by manifest permissions

- [ ] Додати allowlist bridge capabilities per app
	- DoD: не кожна web app автоматично має весь Orc bridge

- [ ] Заборонити remote network by default або винести в explicit permission
	- DoD: generated app не має тихого зовнішнього доступу без рішення користувача

- [ ] Додати inspector/debug mode для web runtime apps
	- DoD: під час розробки видно console errors, а в normal mode це сховано

### Agent workflow for real apps
- [ ] Додати worker prompt contract для runtime web app generation
	- DoD: агент знає folder structure, manifest schema, bridge API, safe limits

- [ ] Додати route `create runtime web app`
	- DoD: серйозні app requests ідуть не в native Swift і не в simple JSON schema

- [ ] Додати fallback rule: тільки якщо web runtime теж не вистачає, тоді native Swift task
	- DoD: native code стає третім, а не першим вибором для rich apps

### Candidate apps for web runtime
- [ ] `Logo Builder` spike
	- DoD: зрозуміло, чи вистачає web runtime + Orc bridge для asset workflow

- [ ] `Website Builder` spike
	- DoD: зрозуміло, як app показує preview, prompts, generated files, publish flow

- [ ] `Agent Console` spike для Codex/Gemini/Claude
	- DoD: зрозуміло, як web app підписується на output streams Orc workers

### Migration policy
- [ ] Класифікувати існуючі built-in app-и: лишити native / перенести в declarative / перенести в web runtime
	- DoD: є таблиця рішень по кожній app

- [ ] Не переносити `voice HUD`, `Active Apps`, low-level mac controls у web runtime без окремого рішення
	- DoD: native shell не деградує там, де потрібен macOS-first UX

- [ ] Вибірково перенести всі можливі built-in app-и у runtime/web runtime як stress test
	- DoD: є експериментальна матриця "що вдалося перенести / чого не вистачає runtime stack"

- [ ] Зафіксувати `runtime gaps` після migration spikes
	- DoD: список missing bridge APIs / permissions / UX limits стає основою наступних ітерацій

## P1 — voice loop v1

- [ ] Переробити `DictationService` на live partial transcript callbacks
	- DoD: transcript оновлюється під час мовлення

- [ ] Додати voice state machine: `idle`, `listening`, `thinking`, `speaking`, `awaitingApproval`
	- DoD: state не розвалюється при stop/start

- [ ] Додати `VoiceSessionStore` або окремий state block у `AppStore`
	- DoD: live voice state не розмазаний по view

- [ ] Додати compact voice HUD window
	- DoD: окремий маленький UI для voice mode

- [ ] Показувати в HUD partial transcript
	- DoD: user бачить що Orc почув

- [ ] Показувати в HUD статус: listening / thinking / speaking
	- DoD: немає “тиші без пояснення”

- [ ] Додати hotkey для start/stop voice mode
	- DoD: voice mode керується без мишки

## P1.5 — speech output і inbox озвучка

- [ ] Додати `SpeechOutputService` через `NSSpeechSynthesizer`
	- DoD: Orc може озвучити plain text

- [ ] Додати команду `Read next unread`
	- DoD: Orc читає один наступний inbox item

- [ ] Додати команду `Read all unread`
	- DoD: Orc читає чергу без дублювання

- [ ] Після озвучення виставляти `spokenAt`
	- DoD: вже прочитане голосом не повторюється автоматично

- [ ] Ввести priority order: question > failure > review > info
	- DoD: voice читає справді важливе першим

- [ ] Додати toggle `auto-read new results`
	- DoD: можна ввімкнути або вимкнути автоозвучку

## P2 — live manager session

### Research spikes
- [ ] Spike: `Claude --print --output-format stream-json --input-format stream-json`
	- DoD: одна довга сесія приймає кілька turns

- [ ] Spike: Gemini interactive/resume session
	- DoD: зрозуміло, чи годиться як live manager

- [ ] Spike: Codex remote-control / interactive mode
	- DoD: зрозуміло, чи варто чіпати для live orchestration

- [ ] Зробити порівняння latency / stability / tool-use / recovery
	- DoD: коротка табличка і рішення

### Implementation
- [ ] Ввести протокол `LiveManagerSession`
	- DoD: backend manager можна міняти feature flag-ом

- [ ] Реалізувати `ClaudeLiveManagerSession`
	- DoD: є persistent text session

- [ ] Реалізувати fallback manager session
	- DoD: при збої основного backend є degrade path

- [ ] Додати timeout + reconnect policy
	- DoD: сесія не вмирає від одного збою

- [ ] Логувати manager decisions як event stream
	- DoD: видно що почув → що вирішив → що зробив

## P2.5 — dynamic island / Siri-like UX

- [ ] Зробити окремий always-on-top compact pill window
	- DoD: не треба відкривати великий dashboard для кожної репліки

- [ ] Додати collapsed/expanded states для voice HUD
	- DoD: компактний режим і режим з transcript

- [ ] Додати status animation без heavy visuals
	- DoD: видно life signs, без шуму

- [ ] Додати quick actions у HUD: mute / stop / show inbox / show tasks
	- DoD: базове керування під рукою

## P3 — reliability

- [ ] Onboarding для mic / speech / accessibility / notifications permissions
	- DoD: clean install flow зрозумілий

- [ ] Додати anti-duplicate guard для partial transcript submit
	- DoD: одна фраза не створює два таски

- [ ] Додати unit tests для routing rules
	- DoD: simple intents не ламаються регресіями

- [ ] Додати unit tests для inbox state transitions
	- DoD: read/unread/spoken працюють стабільно

- [ ] Додати golden manual scenarios
	- DoD: є checklist для smoke test перед релізом

## Найближчі задачі

1. [ ] `InboxItem` model
2. [ ] Persist inbox items
3. [ ] Emit inbox items from task completion/failure/question
4. [ ] Inbox tab + unread badge
5. [ ] `SpeechOutputService`
6. [ ] `Read next unread`
7. [ ] `ActionRouter` split

## Runtime mini apps — next slice

1. [ ] `RuntimeMiniAppManifest` schema
2. [ ] runtime apps directory
3. [ ] manifest loader
4. [ ] merge runtime apps into Apps panel
5. [ ] manual `Reload Apps`
6. [ ] `RuntimeMiniAppHostView` with text/input/button
7. [ ] starter `scratchpad` runtime manifest

## Worker hardening — next slice

1. [ ] Відокремити `raw output` vs `cleaned output`
	- DoD: видно що реально прийшло від CLI і що саме бачить user

2. [ ] Нормалізувати `task/worker status contract`
	- DoD: чітко розведені `queued`, `running`, `blocked`, `review`, `failed`, `completed`, `cancelled`

3. [ ] Підчистити `question / blocked` semantics
	- DoD: worker question не виглядає як random fail або noise

4. [ ] Додати session diagnostics у dashboard
	- DoD: видно worker, model, provider, project path, process id, last update

5. [ ] Додати stderr visibility без засмічення main summary
	- DoD: user може окремо побачити error/raw diagnostics

6. [ ] Додати manual smoke flow для Codex / Gemini / Claude
	- DoD: є простий checklist що backend worker не розвалився

7. [ ] Тільки після цього робити `worker bridge`
	- DoD: web runtime не експортує сирий unstable backend

## Review backlog

- [ ] Gemini manager замість простого парсера
- [ ] Вибір orchestrator worker/model у settings
	- REVIEW READY: settings тепер спрощені до 2 flows: `Chat = provider + model`, `Tasks = provider + model`
	- REVIEW READY: окремо видно які provider-и працюють, їхні path-и, і curated model options
- [ ] Швидкі відповіді без створення task
- [ ] Direct task submit
- [ ] Provider/model override з чату
- [ ] Task memory доступна в settings
	- REVIEW READY: Orchestrator Memory section already exists in settings
- [ ] Review state для готових задач
	- REVIEW READY: completed worker goes to `review` before manual complete
- [ ] Built-in mini apps for Orc
	- REVIEW READY: built-in mini apps already shipped for clipboard/active apps/music/image minifier/downloader
- [ ] Gemini support by default
- [ ] Моделі Codex і Gemini розведені коректно
- [ ] Cloudflare/auth HTML noise фільтрується з worker output
	- REVIEW READY: worker output filter already strips Cloudflare/auth HTML challenge noise
- [ ] Не складати ресурси типу music у repo
- [ ] Active apps details + window actions
- [ ] Image minifier не зберігає більший output
- [ ] Downloader icon/style cleanup
- [ ] Базовий UI cleanup для apps/task area