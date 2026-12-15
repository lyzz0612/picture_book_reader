/**
 * StoryBloom R2 书库索引 Worker。
 *
 * - 消费 Cloudflare Queue：R2 的
 *   `<DIRECTORY>/text-books/<bookId>/book.json`（文本故事）与
 *   `<DIRECTORY>/pictures/<bookId>/book.json`（绘本）创建事件
 * - 增量更新 `<DIRECTORY>/index.json`（按 id upsert，重复消费幂等），
 *   文本故事产出 `textOnly` 条目，绘本产出 `pictureBook` 条目
 * - `POST /rebuild`（Bearer REBUILD_TOKEN）投递全量重建任务
 *
 * 所有 index.json 写入都发生在 Queue consumer 里，并把
 * `max_concurrency` 设为 1（见 wrangler.toml），因此读改写天然串行。
 * 全量重建也通过同一个队列执行，避免和增量事件互相覆盖。
 */

import {
  buildEntry,
  normalizeDirectory,
  normalizeIndex,
  parseBookKey,
  replaceEntries,
  subdirectoryOf,
  upsertEntry,
  type BookJson,
  type BookKind,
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
  /**
   * 例如 `picture-book/books`，必须与 R2 事件过滤前缀、App 索引 URL 一致。
   * 其下固定两个子目录：`text-books/`（文本故事）与 `pictures/`（绘本）。
   */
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
  await env.BOOKS.put(indexKey(env), `${JSON.stringify(index, null, 2)}\n`, {
    httpMetadata: {
      contentType: "application/json",
      cacheControl: "no-cache",
    },
  });
}

async function loadEntry(
  env: Env,
  kind: BookKind,
  bookId: string,
): Promise<{ entry: IndexEntry } | { entry: null; reason: string }> {
  const prefix = `${directoryOf(env)}/${subdirectoryOf(kind)}/${bookId}`;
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

  let coverFileName: string | undefined;
  let sizeBytes: number;

  if (kind === "pictureBook") {
    const [cover, zip] = await Promise.all([
      env.BOOKS.head(`${prefix}/cover.webp`),
      env.BOOKS.head(`${prefix}/images.zip`),
    ]);
    if (!cover || !zip) {
      return { entry: null, reason: "缺少 cover.webp 或 images.zip" };
    }
    coverFileName = "cover.webp";
    sizeBytes = zip.size;
  } else {
    // 文字版不要求封面和图片包；有封面就带上，便于书架展示
    const webpCover = await env.BOOKS.head(`${prefix}/cover.webp`);
    const pngCover = webpCover
      ? null
      : await env.BOOKS.head(`${prefix}/cover.png`);
    coverFileName = webpCover ? "cover.webp" : pngCover ? "cover.png" : undefined;
    sizeBytes = bookObject.size;
  }

  const entry = buildEntry({
    bookId,
    kind,
    book,
    directory: env.DIRECTORY,
    publicBaseUrl: env.PUBLIC_BASE_URL,
    updatedAt: bookObject.uploaded.toISOString(),
    sizeBytes,
    coverFileName,
  });
  if (!entry) {
    return { entry: null, reason: "book.json 缺少 pages" };
  }
  return { entry };
}

async function processBook(
  env: Env,
  kind: BookKind,
  bookId: string,
): Promise<void> {
  const result = await loadEntry(env, kind, bookId);
  if (!result.entry) {
    console.warn(`[books-index] 跳过 ${kind}/${bookId}: ${result.reason}`);
    return;
  }

  const index = await readIndex(env);
  await writeIndex(env, upsertEntry(index, result.entry));
  console.log(`[books-index] 更新 ${kind}/${bookId}`);
}

async function rebuild(env: Env): Promise<{ books: number; skipped: number }> {
  const directory = directoryOf(env);
  const books: { kind: BookKind; bookId: string }[] = [];
  let cursor: string | undefined;

  do {
    const page = await env.BOOKS.list({
      prefix: `${directory}/`,
      ...(cursor ? { cursor } : {}),
    });
    for (const object of page.objects) {
      const parsed = parseBookKey(object.key, directory);
      if (parsed) books.push(parsed);
    }
    cursor = page.truncated ? page.cursor : undefined;
  } while (cursor);

  const entries: IndexEntry[] = [];
  let skipped = 0;
  for (const { kind, bookId } of books) {
    const result = await loadEntry(env, kind, bookId);
    if (result.entry) {
      entries.push(result.entry);
    } else {
      skipped += 1;
      console.warn(`[books-index] 重建跳过 ${kind}/${bookId}: ${result.reason}`);
    }
  }

  await writeIndex(env, replaceEntries(entries));
  console.log(
    `[books-index] 全量重建完成: ${entries.length} 本，跳过 ${skipped} 个`,
  );
  return { books: entries.length, skipped };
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

  async queue(batch: MessageBatch<unknown>, env: Env): Promise<void> {
    for (const message of batch.messages) {
      try {
        if (isRebuildMessage(message.body)) {
          await rebuild(env);
          message.ack();
          continue;
        }

        const key = extractObjectKey(message.body);
        const parsed = key ? parseBookKey(key, env.DIRECTORY) : null;
        if (!parsed) {
          // 不是 `<directory>/{text-books,pictures}/<bookId>/book.json`，直接丢弃，避免无意义重试。
          console.warn(`[books-index] 忽略无关消息: ${key ?? "<unknown>"}`);
          message.ack();
          continue;
        }

        await processBook(env, parsed.kind, parsed.bookId);
        message.ack();
      } catch (error) {
        console.error(`[books-index] 处理失败，稍后重试: ${String(error)}`);
        message.retry();
      }
    }
  },
} satisfies ExportedHandler<Env>;
