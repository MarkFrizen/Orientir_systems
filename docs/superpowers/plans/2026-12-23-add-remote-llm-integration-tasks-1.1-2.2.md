# Подключение удалённой LLM — план 1 (задачи 1.1–2.2)

> **For agentic workers:** этот план исполняется через `/opsx-executing-plans add-remote-llm-integration` — он держит `tasks.md` в синхроне. Шаги отмечены чекбоксами (`- [ ]`).

**Goal:** создать метаданные ИИ-классификации (перечисление, регистр-журнал, привилегированный HTTP-модуль, обработка-каркас, подсистемы) и локальный OpenAI-совместимый мок-сервис для тестов.

**Architecture:** аддитивные объекты конфигурации по дизайну D8–D10; мок на Python stdlib повторяет контракт `/v1/chat/completions` и умеет имитировать отказы по маркерам в тексте. Логика модуля и формы — в планах 2–3; здесь только каркасы и тестовая инфраструктура.

**Tech Stack:** 1С:Предприятие 8.3 (BSL, XML-исходники `src/КурсоваяРабота`), скиллы meta-compile / meta-validate / form-compile / form-validate / subsystem-edit / interface-edit / cf-validate, Python 3 (stdlib `http.server`), PowerShell.

**Spec:** `openspec/changes/add-remote-llm-integration/proposal.md`, `design.md`, `specs/ai-classification/spec.md`, `specs/access-roles/spec.md`, `tasks.md`

## Global Constraints

- Платформа: `C:\Program Files (x86)\1cv8\8.3.27.1786\bin` (`.v8-project.json` → `v8path`); файловая ИБ `db\КурсоваяРабота`; пользователь `Администратор` без пароля.
- Перед каждой загрузкой конфигурации в базу — `1c-lsp-diagnostics` по изменённым `.bsl`, ноль диагностик `severity = 1`.
- Поиск и навигация по `.bsl` — только MCP `1c-lsp-navigation` / `1c-lsp-diagnostics`; grep по `.bsl` запрещён. `lsp-skill-server` запущен, `root_path` = корень репозитория (`GET http://127.0.0.1:4000/api/projects`).
- Комментарии и пользовательские сообщения — на русском; файлы UTF-8 без BOM; имена объектов метаданных — русские, как в проекте.
- Файловая ИБ однопользовательская: перед каждым запуском 1С убивать процессы `1cv8*`. При зависании/падении — искать свежий `Ошибка_*.zip` в корне, читать `report.json` (`errorInfo.applicationErrorInfo.errors`), не повторять операцию без изменения причины.
- Спека: порог уверенности **0,7**; тайм-аут вызова **10 секунд**; автоматических повторов нет; при отказе документ не изменяется; тип сопоставляется по точному имени элемента справочника, новые элементы не создаются.
- Мок: адрес `http://127.0.0.1:8765/v1`, модель `mock-model`, ключ `test`.
- Модули объектов документов (`ObjectModule.bsl`) не меняются.
- Коммиты чистые, conventional commits; `openspec/changes/**/tasks.md` вручную не править (синхронизирует `/opsx-executing-plans`).

## Review Focus

1. `Privileged=true` у модуля не применился (в конфигурации пока нет ни одного привилегированного общего модуля) → вызов из сеанса оператора упадёт на правах чтения `НастройкиИнтеграций`. Тест: задача 3 — дословная проверка флага в XML; поведенческая проверка прав — план 3, задача 7.2.
2. Измерение `Объект` журнала создано с одиночным типом вместо составного → записи по инцидентам не пишутся. Тест: задача 2 — два `v8:Type` в XML; поведенческий — план 2, сценарий `ai-incident-ok`.
3. Мок отвечает не в формате OpenAI (нет `choices[0].message.content`) → разбор развалится на реальном провайдере. Тест: задача 7, шаг 3 — дословная структура ответа.
4. Маркер тайм-аута мока спит меньше 10 с → сценарий тайм-аута ложно зелёный. Тест: задача 7 — `[TIMEOUT]` спит 15 с, обычный запрос отвечает быстрее 1 с.
5. Команда регистра не скрылась в навигации администратора → журнал торчит в интерфейсе. Тест: задача 5 — `Visibility`/`xr:Common=false` дословно + interface-validate.

---

<!-- openspec-task: 1.1 -->
### Task 1: Перечисление `СтатусыВызоваИИ`

**Files:**
- Create: `src/КурсоваяРабота/Enums/СтатусыВызоваИИ.xml` (и `Ext/`, если создаёт скилл)

**Interfaces:**
- Consumes: паттерн `src/КурсоваяРабота/Enums/ВидыИнтеграций.xml` (`EnumValue` с `Name` + `Synonym`)
- Produces: `EnumRef.СтатусыВызоваИИ` со значениями `Успешно`, `Ошибка`, `Таймаут` — используется журналом (план 2, задача 2)

- [ ] **Step 1: Создать перечисление скиллом meta-compile**

Определение: имя `СтатусыВызоваИИ`, синоним «Статусы вызова ИИ», значения `Успешно` («Успешно»), `Ошибка` («Ошибка»), `Таймаут` («Таймаут»). Быстрый выбор — как у `ВидыИнтеграций`.

- [ ] **Step 2: Валидировать**

Run: скилл `meta-validate` по объекту; затем прочитать XML.
Expected: валидация без ошибок; в `ChildObjects` ровно три `EnumValue` с указанными именами.

- [ ] **Step 3: Commit**

```bash
git add src/КурсоваяРабота/Enums/СтатусыВызоваИИ.xml src/КурсоваяРабота/Enums/СтатусыВызоваИИ
git commit -m "feat: enum СтатусыВызоваИИ for AI call journal"
```

<!-- openspec-task: 1.2 -->
### Task 2: Регистр сведений `ИсторияВызововИИ`

**Files:**
- Create: `src/КурсоваяРабота/InformationRegisters/ИсторияВызововИИ.xml`

**Interfaces:**
- Consumes: `EnumRef.СтатусыВызоваИИ` (задача 1); паттерн `InformationRegisters/НастройкиИнтеграций.xml` (`Nonperiodical`/`Independent`)
- Produces: регистр для записи вызовов (план 2, задача 2) и прав (план 3, задача 7.2). Состав по дизайну D8:
  - Периодичность: `Second` (в пределах секунды), режим записи `Independent`
  - Измерение `Объект`: составной тип `cfg:DocumentRef.ЗаявкаТуристаНаМаршруте` + `cfg:DocumentRef.Инцидент`
  - Реквизиты: `Сотрудник` (`cfg:CatalogRef.Сотрудники`), `Запрос` (строка 10000), `Ответ` (строка 10000), `ПредложенныйТип` (строка 100), `Confidence` (число 3.2), `Статус` (`cfg:EnumRef.СтатусыВызоваИИ`), `ДлительностьМС` (число 10.0)

- [ ] **Step 1: Создать регистр скиллом meta-compile**

Состав — дословно по блоку Interfaces. Составной тип измерения: два значения `v8:Type` в одном `<Type>` (в конфигурации примеров нет — скилл генерирует по списку типов).

- [ ] **Step 2: Валидировать и проверить состав**

Run: скилл `meta-validate`; прочитать XML регистра.
Expected: без ошибок; `InformationRegisterPeriodicity=Second`, `WriteMode=Independent`; у измерения `Объект` два `v8:Type`; семь реквизитов с типами и длинами из Interfaces.

- [ ] **Step 3: Commit**

```bash
git add src/КурсоваяРабота/InformationRegisters/ИсторияВызововИИ.xml src/КурсоваяРабота/InformationRegisters/ИсторияВызововИИ
git commit -m "feat: information register ИсторияВызововИИ (AI call journal)"
```

<!-- openspec-task: 1.3 -->
### Task 3: Общий модуль `РаботаСВнешнимиСервисами` (каркас)

**Files:**
- Create: `src/КурсоваяРабота/CommonModules/РаботаСВнешнимиСервисами.xml`
- Create: `src/КурсоваяРабота/CommonModules/РаботаСВнешнимиСервисами/Ext/Module.bsl`

**Interfaces:**
- Consumes: паттерн флагов `CommonModules/ОбменCSV.xml`
- Produces: модуль, в который план 2 добавляет функции `ПолучитьНастройкиИИ`, `ОбезличитьТекст`, `КлассифицироватьТекст`, `СписокИменТипов`, `НайтиТипПоИмени`, `ДостаточнаУверенность`, `ПрименитьКлассификациюЗаявки`, `ПрименитьКлассификациюИнцидента`

- [ ] **Step 1: Создать модуль скиллом meta-compile**

Флаги: `Server=true`, `Privileged=true`, `ClientManagedApplication=false`, `ExternalConnection=false`, `ClientOrdinaryApplication=false`, `ServerCall=false`, `Global=false`, `ReturnValuesReuse=DontUse`. Синоним «Работа с внешними сервисами», комментарий «HTTP-клиент ИИ-сервиса и прикладные функции классификации».

- [ ] **Step 2: Каркас модуля**

`Module.bsl`: области `#Область ПрограммныйИнтерфейс` / `#КонецОбласти`, `#Область СлужебныеПроцедурыИФункции` / `#КонецОбласти` — пустые, с комментарием назначения. UTF-8 без BOM.

- [ ] **Step 3: Проверить флаги и статику**

Run: прочитать XML модуля; `1c-lsp-diagnostics` по `src/КурсоваяРабота/CommonModules/РаботаСВнешнимиСервисами/Ext/Module.bsl`.
Expected: `<Server>true</Server>`, `<Privileged>true</Privileged>` дословно; ноль диагностик `severity = 1`.

- [ ] **Step 4: Commit**

```bash
git add src/КурсоваяРабота/CommonModules/РаботаСВнешнимиСервисами.xml src/КурсоваяРабота/CommonModules/РаботаСВнешнимиСервисами
git commit -m "feat: privileged server common module РаботаСВнешнимиСервисами scaffold"
```

<!-- openspec-task: 1.4 -->
### Task 4: Обработка `КлассификаторОбращений` с формой (каркас)

**Files:**
- Create: `src/КурсоваяРабота/DataProcessors/КлассификаторОбращений.xml`
- Create: `src/КурсоваяРабота/DataProcessors/КлассификаторОбращений/Forms/Форма/Ext/Form.xml` (+ `Ext/Form/Module.bsl`)

**Interfaces:**
- Consumes: паттерн `DataProcessors/ПросроченныеСрокиИSLA`
- Produces: обработка с формой `Форма`; план 3 (задача 7.1) добавляет динамический список и логику команды `КлассифицироватьВыбранные`

- [ ] **Step 1: Создать обработку скиллом meta-compile**

Имя `КлассификаторОбращений`, синоним «Классификатор обращений», основная форма `Форма`.

- [ ] **Step 2: Создать форму скиллом form-compile (каркас)**

Реквизит `Объект` (тип `ExternalDataProcessorObject` не нужен — это объект конфигурации: `DataProcessorObject.КлассификаторОбращений`), реквизит формы `ВидОбъекта` (строка: «Заявка» / «Инцидент»), команда `КлассифицироватьВыбранные` (заголовок «Классифицировать выбранные») с пустым обработчиком-заглушкой `Сообщить("Логика пакетной классификации будет реализована в задаче 7.1.")`. Динамический список НЕ добавлять здесь.

- [ ] **Step 3: Валидировать**

Run: скиллы `meta-validate`, `form-validate`; `1c-lsp-diagnostics` по модулю формы.
Expected: без ошибок; ноль `severity = 1`.

- [ ] **Step 4: Commit**

```bash
git add src/КурсоваяРабота/DataProcessors/КлассификаторОбращений.xml src/КурсоваяРабота/DataProcessors/КлассификаторОбращений
git commit -m "feat: data processor КлассификаторОбращений with form scaffold"
```

<!-- openspec-task: 1.5 -->
### Task 5: Подсистемы и командный интерфейс

**Files:**
- Modify: `src/КурсоваяРабота/Subsystems/ОператорСопровождения.xml` (Content)
- Modify: `src/КурсоваяРабота/Subsystems/МенеджерПоПретензиям.xml` (Content)
- Modify: `src/КурсоваяРабота/Subsystems/РуководительНаправления.xml` (Content)
- Modify: `src/КурсоваяРабота/Subsystems/АдминистраторИС.xml` (Content)
- Modify: `src/КурсоваяРабота/Subsystems/АдминистраторИС/Ext/CommandInterface.xml`

**Interfaces:**
- Consumes: паттерн включения `<xr:Item xsi:type="xr:MDObjectRef">DataProcessor.ПросроченныеСрокиИSLA</xr:Item>` (пример: `Subsystems/РуководительНаправления/Subsystems/Эскалации.xml:21`); паттерн скрытия из `АдминистраторИС/Ext/CommandInterface.xml`
- Produces: навигация обработки в трёх ролевых разделах; скрытая команда журнала у администратора (права — план 3, задача 7.2)

- [ ] **Step 1: Включить объекты скиллом subsystem-edit**

`DataProcessor.КлассификаторОбращений` → в `ОператорСопровождения`, `МенеджерПоПретензиям`, `РуководительНаправления` (верхний уровень). `InformationRegister.ИсторияВызововИИ` → в `АдминистраторИС` (верхний уровень).

- [ ] **Step 2: Скрыть команду журнала скиллом interface-edit**

В `АдминистраторИС/Ext/CommandInterface.xml` добавить по образцу существующих скрытых команд:

```xml
<Command name="InformationRegister.ИсторияВызововИИ.StandardCommand.OpenList"><Visibility><xr:Common>false</xr:Common></Visibility></Command>
```

- [ ] **Step 3: Проверить**

Run: скилл `subsystem-info` по четырём подсистемам; скилл `interface-validate`.
Expected: включения видны; interface-validate без ошибок; команда `OpenList` журнала имеет `xr:Common=false`.

- [ ] **Step 4: Commit**

```bash
git add src/КурсоваяРабота/Subsystems
git commit -m "feat: include AI classifier and call journal in subsystems"
```

<!-- openspec-task: 1.6 -->
### Task 6: Статическая проверка конфигурации

**Files:**
- Modify: только исправления по результатам проверки (если нужны)

**Interfaces:**
- Consumes: все объекты задач 1–5
- Produces: зелёная статика перед загрузкой в ИБ (план 2, задача 3.4)

- [ ] **Step 1: LSP-диагностика всех новых модулей**

Run: `1c-lsp-diagnostics` по `CommonModules/РаботаСВнешнимиСервисами/Ext/Module.bsl` и `DataProcessors/КлассификаторОбращений/Forms/Форма/Ext/Form/Module.bsl`.
Expected: ноль `severity = 1` по каждому.

- [ ] **Step 2: Валидация конфигурации**

Run: скилл `cf-validate`.
Expected: без ошибок. При находках — исправить, повторить шаг 1, закоммитить исправления (`fix: ...`).

<!-- openspec-task: 2.1 -->
### Task 7: Мок-сервис `build/llm-mock/server.py`

**Files:**
- Create: `build/llm-mock/server.py`

**Interfaces:**
- Consumes: имена элементов демо-НСИ (закреплены в `epf/ЗаполнениеНСИ`): заявки — `Медицинская помощь`, `Диетическое питание`, `Бытовой вопрос`, `Прочее`, `Организация досуга`, `Ранний заезд / поздний выезд`; инциденты — `Задержка трансфера`, `Несоответствие номера`, `Пищевое отравление`, `Отмена экскурсии`, `Ненадлежащая уборка`, `Потеря багажа`, `Поздний выезд из номера`, `Нет горячей воды`, `Отказ в заселении`, `Нарушение времени трансфера`, `Грубость персонала`, `Отравление в ресторане`, `Отмена экскурсии по погоде`, `Двойное бронирование`, `Проблемы с визой`
- Produces: endpoint `POST http://127.0.0.1:8765/v1/chat/completions` для плана 2 (сценарии `epf/ТестИИ`) и ручных проверок

- [ ] **Step 1: Зафиксировать приёмочные запросы (красный)**

Run: `Invoke-WebRequest -Method POST http://127.0.0.1:8765/v1/chat/completions -Headers @{Authorization='Bearer test'} -ContentType 'application/json' -Body '{"model":"mock-model","messages":[{"role":"user","content":"Объект: ЗаявкаТуристаНаМаршруте\nТекст: у туриста температура и болит живот"}]}'`
Expected: ошибка соединения (сервер не поднят) — это красная базовая линия.

- [ ] **Step 2: Реализовать сервер (stdlib, без зависимостей)**

`http.server.ThreadingHTTPServer`, порт 8765. Поведение:
- Без заголовка `Authorization: Bearer test` → 401.
- Тело: JSON OpenAI chat completions; берётся последнее сообщение с `role=user`; в его `content` ищется строка `Объект: <имя>` (по умолчанию — заявка) и маркеры.
- Маркеры (подстрока в тексте, регистронезависимо): `[TIMEOUT]` → `time.sleep(15)` затем обычный ответ; `[HTTP500]` → ответ 500; `[BADJSON]` → `content = "это не JSON"`; `[LOWCONF]` → confidence 0.5; `[UNKNOWN]` → `type = "Несуществующий тип"`; `[FENCE]` → content обёрнут в ```` ```json ... ``` ````.
- Ключевые слова (НРег, порядок проверки сверху вниз; для заявки): `температур|болит|врач|медицин|скорая|тошн` → `Медицинская помощь` 0.95; `вегетариан|диет|питани|аллерг|меню` → `Диетическое питание` 0.9; `экскурс|досуг|развлеч` → `Организация досуга` 0.85; `заезд|выезд|ранн|поздн` → `Ранний заезд / поздний выезд` 0.85; `номер|уборк|полотенц|кондиционер|быт` → `Бытовой вопрос` 0.9; иначе → `Прочее` 0.8.
- Для инцидента: `отравл` → `Пищевое отравление` 0.9; `трансфер|задержк` → `Задержка трансфера` 0.9; `несоответств` → `Несоответствие номера` 0.9; `багаж` → `Потеря багажа` 0.9; `горячей воды|нет воды` → `Нет горячей воды` 0.85; `отказ.*засел|не заселил` → `Отказ в заселении` 0.9; `уборк` → `Ненадлежащая уборка` 0.85; `груб` → `Грубость персонала` 0.85; иначе → `type=""`, confidence 0.3.
- Ответ 200, тело (дословная структура):

```json
{"id":"chatcmpl-mock","object":"chat.completion","created":0,"model":"mock-model",
 "choices":[{"index":0,"message":{"role":"assistant","content":"{\"type\":\"<тип>\",\"confidence\":<число>}"},"finish_reason":"stop"}],
 "usage":{"prompt_tokens":0,"completion_tokens":0,"total_tokens":0}}
```

- Маркеры вырезаются из текста перед разбором ключевых слов; `[LOWCONF]`/`[UNKNOWN]`/`[FENCE]` комбинируются с обычным подбором типа.

- [ ] **Step 3: Прогнать приёмку (зелёный)**

Run: запрос из шага 1; затем варианты с маркерами `[FENCE]`, `[LOWCONF]`, `[UNKNOWN]`, `[BADJSON]`, `[HTTP500]`, `[TIMEOUT]` (для последнего — `Measure-Command` или тайм-аут запроса 20 с).
Expected: обычный запрос < 1 с, `choices[0].message.content` содержит `{"type":"Медицинская помощь","confidence":0.95}`; `[FENCE]` — content в ```json-блоке; `[LOWCONF]` — 0.5; `[UNKNOWN]` — «Несуществующий тип»; `[BADJSON]` — content без JSON; `[HTTP500]` — код 500; `[TIMEOUT]` — ответ не ранее 15 с; без Bearer — 401.

- [ ] **Step 4: Commit**

```bash
git add build/llm-mock/server.py
git commit -m "feat: OpenAI-compatible LLM mock with failure markers"
```

<!-- openspec-task: 2.2 -->
### Task 8: README мок-сервиса

**Files:**
- Create: `build/llm-mock/README.md`

**Interfaces:**
- Consumes: сервер задачи 7
- Produces: инструкция запуска для плана 2 (раннер) и плана 3 (ручные проверки), пример заполнения `НастройкиИнтеграций.ИИСервис`

- [ ] **Step 1: Написать README**

Содержит: запуск `python build/llm-mock/server.py` (порт 8765, остановка Ctrl+C); таблица маркеров с семантикой; примеры `Invoke-WebRequest` для заявки и инцидента; таблица «ключевое слово → тип → confidence» по обоим справочникам; пример записи настройки: `АдресСервера=http://127.0.0.1:8765/v1`, `Логин=mock-model`, `Пароль=test`, `Активно=Истина`; оговорка «HTTP только для локального теста, продуктовый адрес — HTTPS».

- [ ] **Step 2: Проверить воспроизводимость**

Run: поднять сервер строго по README из нового терминала, выполнить пример запроса из README.
Expected: ответ совпадает с примером в README.

- [ ] **Step 3: Commit**

```bash
git add build/llm-mock/README.md
git commit -m "docs: llm-mock usage and markers"
```