/**
 * StoryBloom R2 绘本索引 Worker。
 *
 * - 消费 Cloudflare Queue：R2 的 `<DIRECTORY>/<bookId>/book.json` 创建事件
 * - 增量更新 `<DIRECTORY>/index.json`（按 id upsert，重复消费幂等）
 * - `POST /rebuild`（Bearer REBUILD_TOKEN）投递全量重建任务
 * - Cron（每 5 分钟）直接执行全量重建，替代付费的 R2 事件通知
 *
 * 所有 index.json 写入都发生在 Queue consumer 里，并把
 * `max_concurrency` 设为 1（见 wrangler.toml），因此读改写天然串行。
 * 全量重建也通过同一个队列执行，避免和增量事件互相覆盖。
 */

import {
  buildEntry,
  buildTextEntry,
  normalizeDirectory,
  normalizeIndex,
  parseBookKey,
  referencedPageImages,
  replaceEntries,
  upsertEntry,
  type BookFormat,
  type BookJson,
  type IndexEntry,
  type IndexFile,
} from "./index-builder";

type RebuildMessage = { type: "rebuild" };

interface R2EventMessage {
  object?: {
    key?: unknown;
  };
}

export interface Env {
  BOOKS: R2Bucket;
  BOOK_EVENTS: Queue<R2EventMessage | RebuildMessage>;
  /** 例如 `picture-book/books`，必须与 R2 事件过滤前缀、App 索引 URL 一致。 */
  DIRECTORY: string;
  /** 例如 `https://r2.skyup.top`。 */
  PUBLIC_BASE_URL: string;
  /** 全量重建入口的 Bearer token，用 `wrangler secret put REBUILD_TOKEN` 配置。 */
  REBUILD_TOKEN?: string;
}

function directoryOf(env: Env): string {
  return normalizeDirectory(env.DIRECTORY);
}

function indexKey(env: Env): string {
  return `${directoryOf(env)}/index.json`;
}

async function readIndex(env: Env): Promise<IndexFile> {
  const object = await env.BOOKS.get(indexKey(env));
  if (!object) return { books: [] };
  try {
    return normalizeIndex(JSON.parse(await object.text()));
  } catch (error) {
    console.warn(`[books-index] index.json 解析失败，按空索引处理: ${String(error)}`);
    return { books: [] };
  }
}

async function writeIndex(env: Env, index: IndexFile): Promise<void> {
  const key = indexKey(env);
  await env.BOOKS.put(key, `${JSON.stringify(index, null, 2)}\n`, {
    httpMetadata: {
      contentType: "application/json",
      cacheControl: "no-cache",
    },
  });
  console.info(`[books-index] 写入索引 ${key}：${index.books.length} 条`);
}

/** 文字版封面可选：优先用 book.json 引用的文件名，否则探测常见封面名。 */
async function loadTextCover(
  env: Env,
  prefix: string,
  book: BookJson,
): Promise<{ name: string; size: number } | null> {
  let referenced: string | null = null;
  for (const value of [book.cover, book.coverPath]) {
    if (typeof value !== "string") continue;
    const name = value.trim().split("/").pop();
    if (name) {
      referenced = name;
      break;
    }
  }

  const names = referenced
    ? [referenced]
    : ["cover.webp", "cover.png", "cover.jpg", "cover.jpeg"];
  const objects = await Promise.all(
    names.map((name) => env.BOOKS.head(`${prefix}/${name}`)),
  );
  const index = objects.findIndex((object) => object !== null);
  if (index < 0) return null;

  const name = names[index];
  const object = objects[index];
  return name && object ? { name, size: object.size } : null;
}

async function loadEntry(
  env: Env,
  bookPath: string,
): Promise<{ entry: IndexEntry } | { entry: null; reason: string }> {
  const prefix = `${directoryOf(env)}/${bookPath}`;
  const bookObject = await env.BOOKS.get(`${prefix}/book.json`);
  if (!bookObject) {
    return { entry: null, reason: "book.json 不存在" };
  }

  let book: BookJson;
  try {
    book = JSON.parse(await bookObject.text()) as BookJson;
  } catch {
    return { entry: null, reason: "book.json 不是合法 JSON" };
  }
  if (!Array.isArray(book.pages) || book.pages.length === 0) {
    return { entry: null, reason: "book.json 缺少 pages" };
  }

  if (bookPath.startsWith("text-books/")) {
    const cover = await loadTextCover(env, prefix, book);
    const entry = buildTextEntry({
      bookPath,
      book,
      directory: env.DIRECTORY,
      publicBaseUrl: env.PUBLIC_BASE_URL,
      updatedAt: bookObject.uploaded.toISOString(),
      sizeBytes: bookObject.size + (cover?.size ?? 0),
      coverName: cover?.name ?? null,
    });
    if (!entry) {
      return { entry: null, reason: "book.json 结构不完整" };
    }
    return { entry };
  }

  const [cover, zip] = await Promise.all([
    env.BOOKS.head(`${prefix}/cover.webp`),
    env.BOOKS.head(`${prefix}/images.zip`),
  ]);
  if (!cover) {
    return { entry: null, reason: "缺少 cover.webp" };
  }

  let format: BookFormat = "images";
  let sizeBytes = 0;

  if (zip) {
    // 旧格式：有 images.zip 就按 zip 处理，体积沿用压缩包大小。
    format = "zip";
    sizeBytes = zip.size;
  } else {
    // 新格式：内页图片与 book.json 平铺同级，逐张校验并累加体积。
    const pageImages = referencedPageImages(book.pages);
    if (pageImages.length === 0) {
      return { entry: null, reason: "book.json 没有引用内页图片" };
    }

    const pageObjects = await Promise.all(
      pageImages.map((name) => env.BOOKS.head(`${prefix}/${name}`)),
    );
    const counted = new Set(["cover.webp"]);
    sizeBytes = cover.size;
    for (let index = 0; index < pageImages.length; index += 1) {
      const name = pageImages[index] ?? "";
      const object = pageObjects[index];
      if (!object) {
        return { entry: null, reason: `缺少内页图片 ${name}` };
      }
      if (counted.has(name)) continue;
      counted.add(name);
      sizeBytes += object.size;
    }
  }

  const entry = buildEntry({
    bookPath,
    book,
    directory: env.DIRECTORY,
    publicBaseUrl: env.PUBLIC_BASE_URL,
    updatedAt: bookObject.uploaded.toISOString(),
    sizeBytes,
    format,
  });
  if (!entry) {
    return { entry: null, reason: "book.json 结构不完整" };
  }
  return { entry };
}

async function processBook(env: Env, bookPath: string): Promise<void> {
  const result = await loadEntry(env, bookPath);
  if (!result.entry) {
    console.warn(`[books-index] 跳过 ${bookPath}: ${result.reason}`);
    return;
  }

  const index = await readIndex(env);
  await writeIndex(env, upsertEntry(index, result.entry));
  console.log(`[books-index] 更新 ${bookPath}`);
}

type RebuildTrigger = "http" | "cron";

async function rebuild(
  env: Env,
  trigger: RebuildTrigger,
): Promise<{ scanned: number; books: number; skipped: number }> {
  const startedAt = Date.now();
  const directory = directoryOf(env);
  console.info(
    `[books-index] 重建开始 trigger=${trigger} directory=${directory}`,
  );

  const keyCounts = { total: 0, textBooks: 0, pictures: 0, legacy: 0 };
  const bookPaths: string[] = [];
  let cursor: string | undefined;

  do {
    const page = await env.BOOKS.list({
      prefix: `${directory}/`,
      ...(cursor ? { cursor } : {}),
    });
    for (const object of page.objects) {
      keyCounts.total += 1;
      const bookPath = parseBookKey(object.key, directory);
      if (!bookPath) continue;
      if (bookPath.startsWith("text-books/")) {
        keyCounts.textBooks += 1;
      } else if (bookPath.startsWith("pictures/")) {
        keyCounts.pictures += 1;
      } else {
        keyCounts.legacy += 1;
      }
      bookPaths.push(bookPath);
    }
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);

  console.info(
    `[books-index] 扫描到 ${keyCounts.total} 个 key：text-books ${keyCounts.textBooks} 个，pictures ${keyCounts.pictures} 个，旧格式 ${keyCounts.legacy} 个`,
  );

  const entries: IndexEntry[] = [];
  let skipped = 0;
  for (const bookPath of bookPaths) {
    const result = await loadEntry(env, bookPath);
    const bookId = bookPath.split("/").pop() ?? bookPath;
    if (result.entry) {
      entries.push(result.entry);
      const format = result.entry.format
        ? ` format=${result.entry.format}`
        : "";
      console.log(
        `[books-index] 收录 bookId=${bookId} path=${bookPath} mode=${result.entry.mode}${format}`,
      );
    } else {
      skipped += 1;
      console.log(
        `[books-index] 跳过 bookId=${bookId} path=${bookPath}: ${result.reason}`,
      );
    }
  }

  const index = replaceEntries(entries);
  await writeIndex(env, index);
  console.info(
    `[books-index] 重建结束 trigger=${trigger} 耗时 ${Date.now() - startedAt}ms：扫描 key ${keyCounts.total} 个，写入 ${entries.length} 本，跳过 ${skipped} 个`,
  );
  return { scanned: bookPaths.length, books: entries.length, skipped };
}

function extractObjectKey(body: unknown): string | null {
  if (!body || typeof body !== "object") return null;
  const object = (body as { object?: unknown }).object;
  if (!object || typeof object !== "object") return null;
  const key = (object as { key?: unknown }).key;
  return typeof key === "string" ? key : null;
}

function isRebuildMessage(body: unknown): body is RebuildMessage {
  return (
    !!body &&
    typeof body === "object" &&
    (body as { type?: unknown }).type === "rebuild"
  );
}

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
    },
  });
}

/** 固定时间比较，避免通过响应时间猜测 token。 */
function safeEqual(left: string, right: string): boolean {
  const a = new TextEncoder().encode(left);
  const b = new TextEncoder().encode(right);
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let index = 0; index < a.length; index += 1) {
    diff |= (a[index] ?? 0) ^ (b[index] ?? 0);
  }
  return diff === 0;
}

async function handleFetch(request: Request, env: Env): Promise<Response> {
  const url = new URL(request.url);

  if (url.pathname === "/rebuild") {
    if (request.method !== "POST") {
      return json({ error: "method not allowed" }, 405);
    }
    const token = env.REBUILD_TOKEN;
    if (!token) {
      return json({ error: "REBUILD_TOKEN 未配置" }, 500);
    }
    const authorized = safeEqual(
      request.headers.get("Authorization") ?? "",
      `Bearer ${token}`,
    );
    if (!authorized) {
      return json({ error: "unauthorized" }, 401);
    }

    // 交给串行的 Queue consumer 执行，避免与增量事件并发改写 index.json。
    await env.BOOK_EVENTS.send({ type: "rebuild" });
    return json({ queued: true }, 202);
  }

  if (url.pathname === "/") {
    return json({
      ok: true,
      directory: directoryOf(env),
      index: `${env.PUBLIC_BASE_URL.replace(/\/+$/g, "")}/${indexKey(env)}`,
    });
  }

  return json({ error: "not found" }, 404);
}

export default {
  fetch: handleFetch,

  /**
   * 定时全量重建（wrangler.toml 的 crons 触发器），不经过 HTTP、不校验 token，
   * 直接复用 rebuild()，避免依赖付费的 R2 事件通知。
   */
  async scheduled(
    _controller: ScheduledController,
    env: Env,
    _ctx: ExecutionContext,
  ): Promise<void> {
    try {
      await rebuild(env, "cron");
    } catch (error) {
      console.error(`[books-index] 定时重建失败: ${String(error)}`);
      throw error;
    }
  },

  async queue(batch: MessageBatch<unknown>, env: Env): Promise<void> {
    for (const message of batch.messages) {
      try {
        if (isRebuildMessage(message.body)) {
          await rebuild(env, "http");
          message.ack();
          continue;
        }

        const key = extractObjectKey(message.body);
        const bookPath = key ? parseBookKey(key, env.DIRECTORY) : null;
        if (!bookPath) {
          // 不是 `<directory>/(pictures|text-books/)?<bookId>/book.json`，
          // 直接丢弃，避免无意义重试。
          console.warn(`[books-index] 忽略无关消息: ${key ?? "<unknown>"}`);
          message.ack();
          continue;
        }

        await processBook(env, bookPath);
        message.ack();
      } catch (error) {
        console.error(`[books-index] 处理失败，稍后重试: ${String(error)}`);
        message.retry();
      }
    }
  },
} satisfies ExportedHandler<Env>;
