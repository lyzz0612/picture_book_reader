# picture_book_reader 全仓库代码评审

- 评审日期：2026-12-15
- 评审范围：整个仓库（`lib/`、`worker/src/`、`.github/workflows/`、`scripts/`、Android 签名与清单、目录约定），不限于最近提交
- 评审方式：只读评审，未修改任何代码
- 结论分级：阻断 2 · 高 6 · 中 14 · 低 13

## 已执行的验证

| 项目 | 结果 |
| --- | --- |
| `cd worker && npm ci && npm test` | 通过，1 个文件 23 个用例全绿 |
| `cd worker && npm run typecheck` | 通过，`tsc --noEmit` 无错 |
| `flutter analyze` / `flutter build apk` | **未执行**：本机无 Flutter/Dart 工具链（`flutter`、`dart` 均不存在） |
| App 侧单元测试 | 不存在 `test/` 目录，无可执行用例 |
| `scripts/*.sh` 行为 | 只做静态阅读，未在 CI 环境实跑 |

因此下文中所有 App 侧结论均来自静态分析，未经运行时验证。

---

## 一、阻断（必须在下次发布前处理）

### B1 全量重建口令硬编码在仓库中，等于公开的运维入口

- 位置：[deploy_worker.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/deploy_worker.yml#L102-L108)（`printf '%s' 'lyzz0612' | npx wrangler secret put REBUILD_TOKEN`）、[wrangler.toml](file:///workspace/picture_book_reader-brym047d/worker/wrangler.toml#L9-L10) 注释、[deploy_worker.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/deploy_worker.yml#L14) 文件头说明
- 问题：`POST /rebuild` 的唯一凭据是固定弱口令，且明文写在 workflow 与注释里。任何能读仓库的人都能触发全量重建；该口令我无法评估强度，但按“明文入库即视为泄露”处理。
- 影响：可被反复触发全量扫描（每次 cron 级重建要遍历整个书库、发出大量 R2 请求），放大成本并可能撞配额；凭据无法通过改代码“收回”。
- 修复建议：
  1. 立刻轮换：人工 `wrangler secret put REBUILD_TOKEN`，或由 Secret Gate 下发 `cf/worker/rebuild_token`；
  2. 删除 workflow 明文与注释中的值，改为 `"${CF_REBUILD_TOKEN:?CF_REBUILD_TOKEN 为空}" | npx wrangler secret put REBUILD_TOKEN`，缺失即失败；
  3. 把 `lyzz0612` 记入已泄露凭据清单，检查其它系统是否复用。

### B2 应用签名私钥与口令入库，可被用于伪造“合法更新”

- 位置：`android/app/release.jks`（已提交入库）、[key.properties](file:///workspace/picture_book_reader-brym047d/android/key.properties#L3-L6)（`storePassword=picturebook` / `keyPassword=picturebook`）、[.gitignore](file:///workspace/picture_book_reader-brym047d/.gitignore#L44-L50) 特意用 `!` 放行这两个文件
- 问题：签名私钥 + 口令同时存在仓库里；仓库注释说明这是“MVP 自签名，为覆盖安装刻意为之”，但从安全边界看，它把“谁能读仓库”变成了“谁能签发全网用户都会接受安装的更新包”。
- 影响：结合固定 manifest URL + `REQUEST_INSTALL_PACKAGES` + FileProvider 自动安装链路（[update_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/update_service.dart#L84-L149)），持有仓库读权限的人可以构造与正式包同签名的恶意 APK；设备端“同签名覆盖安装”会正常接受。
- 修复建议：
  1. 换正式 key，keystore 与口令放 CI secrets / Secret Gate，仓库只保留 `key.properties.template`；
  2. 从 `.gitignore` 删掉两条 `!` 放行规则，并把 `key.properties`、`*.jks` 从索引中移除（历史提交需要单独评估是否重写）；
  3. 迁移期保留旧 key 仅用于“校验/兼容旧版本更新”，不再用于新发布；
  4. CI 增加 `apksigner verify --print-certs` 断言签名证书摘要等于预期值（见 M14）。

---

## 二、高（影响正确性、数据一致性或分发安全，应尽快排期）

### H1 文字版与绘本版共用 `<bookId>` 作为主键，索引与本地文件会互相覆盖

- 位置：[index-builder.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index-builder.ts#L157-L197)（`buildEntry` 取 `pathSegments[last]` 作 `id`）、[index-builder.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index-builder.ts#L203-L244)（`buildTextEntry` 同理）、[index-builder.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index-builder.ts#L287-L303)（`upsertEntry` 按 id 替换、`replaceEntries` 用 `Map` 去重）
- App 侧同源：[book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/book_service.dart#L45-L67)（`merged[entry.id]` 只保留一条）、[remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L97-L104)（本地目录名直接用 id）
- 问题：`text-books/book_001` 与 `pictures/book_001` 都会生成 `id = "book_001"`：全量重建时后扫描到的覆盖先扫描到的（`Map.set`），增量 upsert 直接顶掉另一条；App 侧还会把两本书写到同一个本地目录，互相覆盖图片。
- 影响：同一本书同时存在文字版与绘本版（这是产品最自然的形态）时，书架上会凭空少一本；本地缓存被改写后可能出现“绘本模式打开是文字”的错乱。
- 修复建议：索引 id 携带来源（如 `text:<id>` / `pic:<id>`），或强制全局唯一并在冲突时显式跳过 + 打点告警；App 本地目录改为 `books/<mode>/<id>`，合并键同步改。

### H2 索引不提供 sha256，App 的整包完整性校验是死代码

- 位置：[index-builder.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index-builder.ts#L24-L40)（`IndexEntry` 无 `sha256` 字段）、[index-builder.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index-builder.ts#L246-L272)（`isIndexEntry` 不校验该字段）；[remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L419-L425)（`expectedSha != null` 才校验）、[book_index_entry.dart](file:///workspace/picture_book_reader-brym047d/lib/models/book_index_entry.dart#L118-L120)（从索引读 `sha256`）、[remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L763-L771)（`_source.json` 记录 sha256）
- 问题：Worker 从不写 `sha256`，因此 App 侧 `entry.sha256` 恒为 `null`，zip 校验分支永不进入；下载的 `book.json` / `images.zip` / 逐图内容只依赖 TLS。
- 影响：CDN/R2 侧对象被误覆盖或污染时无法发现；与 APK 走 sha256 校验的策略不一致，形成“代码看起来很安全、实际没有校验”的错觉。
- 修复建议：`buildEntry` 对 `images.zip`（或 `book.json`）计算 sha256 写入索引，`isIndexEntry` 校验该字段；App 保持现有校验逻辑即可生效；成本敏感时可只对压缩包做校验。

### H3 cron 全量重建与队列增量写入并发，破坏“读改写串行”的前提

- 位置：[index.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L1-L12)（文件头声明“所有 index.json 写入都发生在 Queue consumer 里”“全量重建也通过同一个队列执行”）、[index.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L361-L372)（`scheduled` 里**直接** `await rebuild(env, "cron")`）、[index.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L199-L209)（队列侧 `readIndex` → `writeIndex` 的 RMW）
- 问题：注释与实现不一致——cron 不走队列，和 consumer 的增量写入并行；`writeIndex` 没有版本号/CAS，后写覆盖先写。
- 影响：新上传的书可能被一份旧快照覆盖丢失（最长 5 分钟自愈），已删除条目可能短暂复活；出现“书架少一本书，过一会儿又好了”的难排查现象。
- 修复建议：`scheduled` 改为 `await env.BOOK_EVENTS.send({ type: "rebuild" })`，与 `/rebuild` 一致；或给索引加 `revision` 并用 R2 条件写（etag / `onlyIf`）做乐观锁，冲突时重试。

### H4 发布链路的默认值 fail-open，manifest 与 APK 可能落到 App 不会读取的前缀

- 位置：[build_and_publish.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/build_and_publish.yml#L142) 与 [#L167](file:///workspace/picture_book_reader-brym047d/.github/workflows/build_and_publish.yml#L167)（`R2_PREFIX: ${{ secrets.R2_PREFIX || 'picture_book_reader' }}`）、[generate_manifest.sh](file:///workspace/picture_book_reader-brym047d/scripts/generate_manifest.sh#L28-L32)（`CDN_BASE` 默认 `https://cdn.example.com/picture_book_reader`）、[constants.dart](file:///workspace/picture_book_reader-brym047d/lib/core/constants.dart#L11-L14)（App 固定读 `https://r2.skyup.top/picture-book/manifest.json`）
- 问题：上传前缀（`R2_PREFIX`，默认 `picture_book_reader`，下划线）与 App 读取路径（`picture-book`，连字符）依赖两个独立 secret 同时对，且缺省值不同；`CDN_BASE` 缺失时会生成指向 `cdn.example.com` 的下载 URL。全流程不会失败，只会“看起来发布成功”。
- 影响：manifest 写到 App 不读的 key 上 → 线上永久“已是最新版本”；或下载 URL 指向假域名 → 更新必然 404。
- 修复建议：按 [deploy_worker.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/deploy_worker.yml#L63-L77) 的写法对空值 fail-fast；把前缀收敛成单一变量并由脚本断言与 `constants.dart` 的 `manifestUrl` 一致；删除 `cdn.example.com` 兜底。

### H5 publish 作业被 `cancel-in-progress` 打断会留下 APK 与 manifest 版本错配

- 位置：[build_and_publish.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/build_and_publish.yml#L11-L13)（并发组取消旧构建）、[#L135-L173](file:///workspace/picture_book_reader-brym047d/.github/workflows/build_and_publish.yml#L135-L173)（先覆盖固定 key 的 APK，再覆盖 manifest）
- 问题：APK 用固定 key 覆盖写，manifest 里的 `sha256` 指向该对象。若在“APK 已上传、manifest 未上传”之间被取消（同一分支连续推送很常见），R2 上是新 APK + 旧 manifest。
- 影响：所有用户下载后 [update_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/update_service.dart#L99-L103) 的 sha256 校验必然失败 → 更新功能整体不可用，直到下一次成功发布。
- 修复建议：发布 job 用 `cancel-in-progress: false`（或独立 environment 锁）；或先写 manifest 到带版本后缀的 key、APK 上传并回读校验后再切换指针；发布末尾加“按 manifest 回下载 APK 并比对 sha256”的自检步骤。

### H6 首次进书架即静默下载整个书库，且重新下载前先删除已有副本

- 位置：[bookshelf_page.dart](file:///workspace/picture_book_reader-brym047d/lib/pages/bookshelf_page.dart#L47-L59)（`_load` 后 `seed(_entries!)`）、[book_download_queue.dart](file:///workspace/picture_book_reader-brym047d/lib/services/book_download_queue.dart#L33-L44)（所有 remote 条目全部入队）、[remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L192-L225)（`dir.delete(recursive: true)` 在下载**之前**）
- 问题：①进入任一模式的书架就会把该模式全部未下载书排队静默下载（当前 40 本），不区分 Wi-Fi/流量；②`download()` 先删旧目录再下载，中途失败时 [catch](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L219-L224) 还会把目录再删一次。
- 影响：移动网络下产生意外流量与存储占用；已可读的书在重新下载失败后变成“云端”，离线场景直接不可读——更新失败不应导致能力回退。
- 修复建议：`seed` 只入队最近阅读/用户点选的书，或加“仅 Wi-Fi 自动下载”开关；下载改为写入 `books/.tmp-<id>` 成功后 `rename` 替换（失败保留旧副本）。

---

## 三、中

### M1 远端索引“成功但为空”与“请求失败”没有区分，空索引会永久使用旧缓存

- [book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/book_service.dart#L32-L43)：`if (fetched.isNotEmpty) _remoteCache = fetched;`
- 远端把书全部下架后，`_remoteCache` 永不更新，书架继续展示已不存在的书；反之首次拉取为空时永远走内置兜底。
- 建议：仅在异常时保留旧缓存；成功即覆盖（含空列表），并用 `debugPrint`/埋点区分两种路径。

### M2 手动下载意图的判断早于 completer 创建，`_currentManual` 对首个手动请求恒为 false

- [book_download_queue.dart](file:///workspace/picture_book_reader-brym047d/lib/services/book_download_queue.dart#L47-L65) 先 `unawaited(_pump())` 再 `return _completerOf(...)`；[#L74-L81](file:///workspace/picture_book_reader-brym047d/lib/services/book_download_queue.dart#L74-L81) 的 `isManual = _completers.containsKey(id)` 取到的是 `false`
- 目前被“下载弹窗不可关闭”掩盖（用户无法再点其它书），但类注释承诺的“手动下载不会被打断”实际不成立；一旦新增“全部下载/队列面板”，手动任务会被下一次请求 `_token?.cancel()` 打断并重排，进度归零、`await` 长时间不返回。
- 建议：`downloadNow` 先登记 completer（或用显式 `_manualIds` 集合），再入队并 pump。

### M3 zip 解压后才校验体积，仍可被压缩炸弹打爆内存

- [remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L427-L442)：`ZipDecoder().decodeBytes(zipBytes)` 先整体解压，随后才累计 `totalBytes` 判断 80MB 上限
- 下载侧 80MB 上限只约束压缩包本身，解压后可达数 GB → OOM/ANR，且发生在主 isolate 的同步解码里。
- 建议：解压前遍历 `archive.files` 累加 `file.size` 预检（解压前可读元数据），超限直接抛 `BookPackageException`。

### M4 资源下载无重试、连接不复用、失败页静默跳过

- [remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L726-L761)：每次请求新建 `http.Client`，只有 5 分钟整体超时，无重试、无并发控制；[#L586-L629](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L586-L629) 逐页串行下载；[#L649-L662](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L649-L662) 单页失败只 `debugPrint` 后跳过
- 弱网下单页失败会让绘本缺页且用户无感知；静默下载 40 本时连接不复用，耗时与失败率被放大。
- 建议：复用单例 client、失败指数退避重试 2–3 次、限制并发（如 4）；有跳过页时在卡片/阅读页给出“内容不完整，点击重试”的可见状态。

### M5 本地书库只增不减，`deleteLocalBook` 没有调用方

- [remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L227-L232)（无引用）、[book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/book_service.dart#L49-L67)（远端消失的书不会清理本地目录）
- 书被下架/改 id 后本地目录永久残留，App 又没有清理入口，存储只涨不降。
- 建议：书架刷新时清理“远端不存在且非收藏”的目录，或在设置页提供“清除已下载内容/查看占用”。

### M6 内置书目兜底会让“远端索引为空”表现成“书还在”

- [book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/book_service.dart#L58-L66)
- 与 M1 同源：远端索引为空时加载 `assets/books/index.json` 的 40 本内置书，运维侧“清空书库”的操作在端上看不出效果，也难以区分“真离线”与“索引被清空”。
- 建议：只在“从未成功拉取过远端索引”时兜底；已成功拉取过（即使为空）不再回退内置书目。

### M7 更新清单解析用硬转型，下载无超时且整包读入内存

- [update_info.dart](file:///workspace/picture_book_reader-brym047d/lib/models/update_info.dart#L40-L54)：`manifest['latestVersion'] as String`、`json['sizeBytes'] as int` 等在字段缺失/类型不符时抛 `TypeError`（不是 `UpdateException`）
- [update_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/update_service.dart#L108-L133)：`_downloadFile` 无超时、无取消，失败后残留部分文件；[#L135-L137](file:///workspace/picture_book_reader-brym047d/lib/services/update_service.dart#L135-L137) 把整个 APK 读进内存算 sha256
- 影响：清单被误改时表现为“更新检查失败”泛化错误；弱网下下载可长时间挂起；低内存设备上 sha256 阶段有 OOM 风险。
- 建议：沿用 [json_value.dart](file:///workspace/picture_book_reader-brym047d/lib/models/json_value.dart#L1-L22) 的宽松解析，缺关键字段时抛 `UpdateException`；下载加超时/取消与 `sizeBytes` 上限校验；改用流式 `sha256.bind(file.openRead())`。

### M8 更新检查只在设置页手动触发，与设计文档不一致

- [main.dart](file:///workspace/picture_book_reader-brym047d/lib/main.dart#L4-L6)、[app.dart](file:///workspace/picture_book_reader-brym047d/lib/app.dart#L9-L17) 无启动检查；[TECH_PROTOTYPE.md](file:///workspace/picture_book_reader-brym047d/docs/TECH_PROTOTYPE.md#L255) 声明“App 启动时请求 manifest.json”
- 自发分发的 MVP 依赖主动更新，用户不点设置就永远收不到新版本。
- 建议：启动后非阻塞检查一次（失败静默），或明确改文档。

### M9 “三处目录一致”只有注释约定，没有任何自动校验

- 约定出现处：[wrangler.toml](file:///workspace/picture_book_reader-brym047d/worker/wrangler.toml#L11-L16)、[wrangler.toml](file:///workspace/picture_book_reader-brym047d/worker/wrangler.toml#L46-L48)、[constants.dart](file:///workspace/picture_book_reader-brym047d/lib/core/constants.dart#L19-L29)、[migrate_text_books.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/migrate_text_books.yml#L10-L11)
- 实际情况见文末核对表：Worker 与 App 一致，但 **R2 事件前缀只存在于 Cloudflare 控制台**，仓库既无法声明也无法复核；漂移时 App 只会静默退化为内置书目。
- 建议：构建/部署时断言 `DIRECTORY` 与 `BOOKS_INDEX_URL` 的路径段一致（脚本或测试）；把 R2 事件配置纳入 IaC/脚本；Worker 增加 `/health` 返回实际 `directory` 与索引条数供巡检。

### M10 定时全量重建的开销随书量线性增长，且大量串行子请求

- [index.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L227-L271)：分页 `list` 整个前缀 + 逐本 `get book.json` + 每本 2–N 次 `head`，且是 `for ... await` 串行；[wrangler.toml](file:///workspace/picture_book_reader-brym047d/worker/wrangler.toml#L50-L52) 每 5 分钟一次
- 书量上千后，每次 cron 会产生数千次 R2 操作与很长的执行时间，可能撞 Worker 时长/子请求限制；一旦失败，队列重试会再放大一轮成本。
- 建议：用 `uploaded` 时间戳与索引 `updatedAt` 比对跳过未变书籍；全量重建降频（如每日一次）并以事件驱动为主；对页图 `head` 做并发批处理。

### M11 队列失败一律重试，无退避也无死信队列

- [index.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L374-L400)（所有异常 `message.retry()`）、[wrangler.toml](file:///workspace/picture_book_reader-brym047d/worker/wrangler.toml#L38-L44)（`max_retries = 10`，未配 `dead_letter_queue`）
- 结构性错误（bucket 绑定错、token 缺失导致的重建失败）会重试 10 次后静默丢弃，只在日志里留痕；一次重建失败会连做 10 次全量扫描。
- 建议：区分永久失败（`ack` + 打点）与瞬时失败；为 rebuild 消息设置更小的重试上限；配置 DLQ 便于事后补偿。

### M12 索引损坏时增量写入会把其余书目整体丢掉

- [index.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L56-L65)（解析失败按 `{ books: [] }` 处理）→ [#L199-L209](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L199-L209)（在空索引上 upsert 后写回）
- 读到半截对象（并发写入窗口）或非法 JSON 时，下一次增量事件会把索引重写成“只有当前这一本”，直到下一次 cron 全量重建（≤5 分钟）才恢复；期间书架近乎清空。
- 建议：解析失败时禁止在该索引上做增量写，改为投递 `{type:'rebuild'}`；写前留存 `index.json.bak`。

### M13 根级旧格式书目要求 `cover.webp`，`cover.png` 会被静默剔除

- [index.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L145-L151)（非 `text-books/` 路径统一 `head cover.webp`，缺失即 `skip`）；[index-builder.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index-builder.ts#L85-L106)（`parseBookKey` 仍接受根级 `<directory>/<bookId>/book.json`）
- 迁移前遗留的根级目录若用 `cover.png`（与内置 `book_001` 一致），全量重建会把它从索引移除，只有一条 warn 日志；App 表现为“这本书没了”。
- 建议：根级与文字版一样探测 `cover.webp|cover.png|cover.jpg`；或在迁移完成后显式拒绝根级路径，并把跳过原因汇总成可观测指标。

### M14 release 签名正确性只依赖 `flutter create` 脚手架，缺少产物级断言

- [build_and_publish.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/build_and_publish.yml#L32-L46)（`flutter create` 生成 scaffolding 后覆盖 `android/app/build.gradle`）、[configure_signing.sh](file:///workspace/picture_book_reader-brym047d/scripts/configure_signing.sh#L17-L82)（脚本只自查字符串是否写入）
- 当前 Flutter 3.24 模板是 Groovy `build.gradle`，一旦 runner/Flutter 版本漂移成 `build.gradle.kts`，脚本写的文件会被忽略 → release 静默落回 debug 签名 → 所有存量用户无法覆盖安装，且 CI 全绿。
- 建议：CI 用 `apksigner verify --print-certs app-release.apk` 断言证书 SHA-256 等于预期值；长期把 Android scaffolding 入库，不用 `flutter create` 现场生成。

---

## 四、低

| 编号 | 位置 | 问题 | 建议 |
| --- | --- | --- | --- |
| L1 | [picture_reader_page.dart](file:///workspace/picture_book_reader-brym047d/lib/pages/picture_reader_page.dart#L62-L71) | `_prevPage` 只把 `_pageDirection` 置 -1，`_segmentDirection` 仍为 1，返回上一页后段落动画方向错 | 一并置 -1 |
| L2 | [picture_reader_page.dart](file:///workspace/picture_book_reader-brym047d/lib/pages/picture_reader_page.dart#L73-L90) | `_finish()` 用页面 context 关闭对话框，依赖“当前栈顶就是弹窗”，后续插入别的路由会误关 | 用 `showDialog` 的 `dialogContext` 或 `rootNavigator` 精确关闭 |
| L3 | [update_dialog.dart](file:///workspace/picture_book_reader-brym047d/lib/widgets/update_dialog.dart#L80-L85) | `onProgress` 里直接 `setState`，无 `mounted` 检查 | 加 `if (!mounted) return;` |
| L4 | [bookshelf_page.dart](file:///workspace/picture_book_reader-brym047d/lib/pages/bookshelf_page.dart#L280-L282) | `finally` 里 `progress.dispose()` 可能早于 `ValueListenableBuilder` 卸载 | 延后到 dialog future 完成后再 dispose |
| L5 | [remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L107-L131) | 索引请求无 ETag/`If-None-Match`，每次进书架全量下载 | 保存 ETag，304 时复用缓存 |
| L6 | [book_index_entry.dart](file:///workspace/picture_book_reader-brym047d/lib/models/book_index_entry.dart#L39-L44)、[book_download_queue.dart](file:///workspace/picture_book_reader-brym047d/lib/services/book_download_queue.dart#L30-L31) | `sizeBytes`、`textInImage`、`isDownloading`、`isQueued` 解析后从未被使用 | 删除或在书架展示体积/下载状态 |
| L7 | [index.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L343-L349) | 根路由公开返回 `directory` 与索引 URL | 生产环境关闭或加 token |
| L8 | [index.ts](file:///workspace/picture_book_reader-brym047d/worker/src/index.ts#L308-L317) | `safeEqual` 长度不等时提前返回，严格意义上不是常量时间 | 先比较固定长度摘要（HMAC）再比较 |
| L9 | [TECH_PROTOTYPE.md](file:///workspace/picture_book_reader-brym047d/docs/TECH_PROTOTYPE.md#L268-L286) | 文档仍是 GitLab CI / `split-per-abi` / `latestBuild` / `book_002` 旧方案，与现状（GitHub Actions、单架构 APK、`latestVersionCode`）不符 | 更新文档或标注为历史设计稿 |
| L10 | [remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L340-L367)、[#L477-L486](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L477-L486) | 图片一律按 basename 落盘，不同子目录同名图片会互相覆盖 | 保留相对路径（安全化后）作为文件名 |
| L11 | [remote_book_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/remote_book_service.dart#L204-L217) | 有 `zipUrl` 就一定走 zip；若远端 `images.zip` 被删，整本下载失败而不会退回逐图 | 404 时回退 `_downloadImagesBook` |
| L12 | [update_service.dart](file:///workspace/picture_book_reader-brym047d/lib/services/update_service.dart#L93-L106) | 临时目录 APK 从不清理，每个版本积累一份 | 安装前/后清理旧包 |
| L13 | [build_and_publish.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/build_and_publish.yml#L4-L8) + [compute_version.sh](file:///workspace/picture_book_reader-brym047d/scripts/compute_version.sh#L13-L19) | 每次 push 到 master 都会以 `run_number` 发布新版本并提示全量用户更新；tag 语义被忽略（`v0.2.0` 仍产出 `0.1.<run>`） | 改为 tag 驱动发布，或对 push 跳过 publish |

---

## 五、`picture-book/books` 三处一致性核对

| 约定点 | 仓库中的实际值 | 位置 | 结论 |
| --- | --- | --- | --- |
| Worker `DIRECTORY` | `picture-book/books` | [wrangler.toml](file:///workspace/picture_book_reader-brym047d/worker/wrangler.toml#L46-L48) | 一致 |
| App `BOOKS_INDEX_URL` 默认值 | `https://r2.skyup.top/picture-book/books/index.json` | [constants.dart](file:///workspace/picture_book_reader-brym047d/lib/core/constants.dart#L24-L29) | 与 DIRECTORY 的路径段一致 |
| Worker `PUBLIC_BASE_URL` | `https://r2.skyup.top`（部署时被 Secret Gate 覆盖） | [wrangler.toml](file:///workspace/picture_book_reader-brym047d/worker/wrangler.toml#L47-L48)、[deploy_worker.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/deploy_worker.yml#L60-L77) | 与 App 索引 host 一致；由 secret 决定，漂移后无法在仓库内发现 |
| R2 事件前缀 | `picture-book/books/`，**仅存在于 Cloudflare 控制台**，仓库里只有注释 | [wrangler.toml](file:///workspace/picture_book_reader-brym047d/worker/wrangler.toml#L11-L16) | 无法版本化、无法复核（见 M9） |
| Apk / manifest 前缀 | `picture_book_reader`（默认值，下划线） | [build_and_publish.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/build_and_publish.yml#L142) | 与 `picture-book` 不一致的默认值（见 H4） |

结论：代码层面 Worker 与 App 的目录约定是自洽的，风险集中在“第三处（R2 事件前缀）”不可见、不可校验，以及更新包前缀的默认值与之不同。

---

## 六、测试缺口

| 缺口 | 证据 | 建议补充的用例 |
| --- | --- | --- |
| App 侧零自动化测试 | 仓库无 `test/` 目录；`pubspec.yaml` 只声明了 `flutter_test` 依赖 | ①`BookIndexEntry.tryFromRemoteJson` 各降级分支；②`BookService.loadIndex` 的“远端非空 / 远端空 / 远端失败 / 本地覆盖”四种组合；③`RemoteBookService` 的 zip 与逐图解析（注入假的 `http.Client`）；④`BookDownloadQueue` 的手动抢占与取消重排（用 `fake_async`） |
| CI 不跑静态检查 | [build_and_publish.yml](file:///workspace/picture_book_reader-brym047d/.github/workflows/build_and_publish.yml#L48-L68) 只有 `pub get` + `build apk` | 增加 `flutter analyze --fatal-infos` 与 `flutter test`（至少对纯逻辑层） |
| Worker 只测纯函数 | [index-builder.test.ts](file:///workspace/picture_book_reader-brym047d/worker/test/index-builder.test.ts) 23 例均针对 `index-builder.ts`；`src/index.ts` 无覆盖 | 用 `vitest-pool-workers` 覆盖：`/rebuild` 鉴权（缺 token/错 token/正确）、队列消息幂等（同一事件重复消费）、`parseBookKey` 与 `text-books`/`pictures` 同 id 冲突场景、cron 与增量并发写 |
| 三处目录约定无测试 | 见 M9 | 加一个读取 `wrangler.toml` 与 `constants.dart` 的一致性断言（Node 脚本或 Dart 测试均可） |
| 发布链路无产物级断言 | 见 M14、H5 | `apksigner verify --print-certs` + 发布后回下载 APK 校验 sha256 |

---

## 七、建议处理顺序

1. **立即**：B1 轮换重建口令、删除仓库明文；B2 评估签名私钥处置方案（是否重签、迁移路径），并停止新增明文凭据。
2. **下次发布前**：H4（前缀 fail-fast + 断言）、H5（发布不取消 + 收尾自检）、M14（签名断言）——这三项直接决定“用户能否收到并装上更新”。
3. **一个迭代内**：H1（id 冲突）、H2（索引 sha256）、H3（cron 改走队列）、H6（静默全量下载与破坏性重下）。
4. **随后**：M 系列（缓存语义、重试、zip 预检、重建成本、DLQ）+ 测试缺口补齐。
5. **随手清理**：L 系列与文档漂移。

> 说明：本报告只做评审，未修改任何代码；未打印任何密钥值，文中引用的口令已按“已泄露”处理并建议轮换。
