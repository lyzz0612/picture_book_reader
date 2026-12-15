/**
 * index.json 的纯函数部分：解析对象 key、构建条目、合并与排序。
 * 抽出来是为了能在不启动 Worker 运行时的情况下做单元测试。
 *
 * 目录约定（<DIRECTORY> 默认 `picture-book/books`）：
 * - `<DIRECTORY>/text-books/<bookId>/book.json` 文本故事 → 文字版条目
 * - `<DIRECTORY>/pictures/<bookId>/book.json`   绘本     → 绘本版条目
 */

/** 文本故事子目录 */
export const TEXT_BOOKS_SUBDIR = "text-books";
/** 绘本子目录 */
export const PICTURE_BOOKS_SUBDIR = "pictures";

/** 书种类，同时作为索引条目的 `mode` */
export type BookKind = "textOnly" | "pictureBook";

export function subdirectoryOf(kind: BookKind): string {
  return kind === "textOnly" ? TEXT_BOOKS_SUBDIR : PICTURE_BOOKS_SUBDIR;
}

export interface BookJson {
  id?: unknown;
  title?: unknown;
  summary?: unknown;
  cover?: unknown;
  category?: unknown;
  estimatedMinutes?: unknown;
  pages?: unknown;
}

export interface IndexEntry {
  id: string;
  title: string;
  mode: BookKind;
  /** 没有封面（文字版常见）时为空串 */
  coverUrl: string;
  bookUrl: string;
  /** 仅绘本版有：内页图片 ZIP */
  zipUrl?: string;
  estimatedMinutes: number;
  sizeBytes: number;
  updatedAt: string;
  textInImage: boolean;
  /** 文字版分类，可选 */
  category?: string;
}

export interface IndexFile {
  books: IndexEntry[];
}

export interface BuildEntryInput {
  bookId: string;
  kind: BookKind;
  book: BookJson;
  directory: string;
  publicBaseUrl: string;
  updatedAt: string;
  sizeBytes: number;
  /** 实际存在的封面文件名（cover.webp / cover.png）；为空表示没有封面 */
  coverFileName?: string;
}

export interface BookKeyParts {
  kind: BookKind;
  bookId: string;
}

/** 目录两侧都不保留 `/`，避免拼出双斜杠。 */
export function normalizeDirectory(value: string): string {
  const trimmed = value.trim().replace(/^\/+|\/+$/g, "");
  if (!trimmed) {
    throw new Error("DIRECTORY 不能为空");
  }
  return trimmed;
}

/**
 * 只接受 `<directory>/<text-books|pictures>/<bookId>/book.json`。
 * 其它对象（包括 `index.json`、更深层级、未知子目录）一律返回 null。
 */
export function parseBookKey(
  key: string,
  directory: string,
): BookKeyParts | null {
  const prefix = `${normalizeDirectory(directory)}/`;
  if (!key.startsWith(prefix)) return null;

  const segments = key.slice(prefix.length).split("/");
  if (segments.length !== 3 || segments[2] !== "book.json") return null;

  const kind: BookKind | null =
    segments[0] === TEXT_BOOKS_SUBDIR
      ? "textOnly"
      : segments[0] === PICTURE_BOOKS_SUBDIR
        ? "pictureBook"
        : null;
  if (!kind) return null;

  const bookId = segments[1];
  if (!bookId || bookId === "." || bookId === "..") return null;
  return { kind, bookId };
}

function textLength(value: unknown): number {
  return typeof value === "string" ? Array.from(value.trim()).length : 0;
}

/** 一页的字数：兼容 `page.text`（StoryBloom 包）与 `page.segments[].text`（App 内置格式）。 */
function pageCharCount(page: unknown): number {
  if (!page || typeof page !== "object") return 0;
  const record = page as { text?: unknown; segments?: unknown };
  const direct = textLength(record.text);
  if (direct > 0) return direct;
  if (!Array.isArray(record.segments)) return 0;
  let total = 0;
  for (const segment of record.segments) {
    if (!segment || typeof segment !== "object") continue;
    total += textLength((segment as { text?: unknown }).text);
  }
  return total;
}

/** ceil(totalChars / 300)，限制在 1–60。 */
export function estimateMinutes(pages: unknown): number {
  let totalChars = 0;
  if (Array.isArray(pages)) {
    for (const page of pages) {
      totalChars += pageCharCount(page);
    }
  }
  return Math.min(60, Math.max(1, Math.ceil(totalChars / 300)));
}

function joinUrl(base: string, ...parts: string[]): string {
  const root = base.trim().replace(/\/+$/g, "");
  const path = parts
    .map((part) => part.replace(/^\/+|\/+$/g, ""))
    .filter((part) => part.length > 0)
    .join("/");
  return path ? `${root}/${path}` : root;
}

/**
 * 由 book.json 构建索引条目；缺少页面等结构性问题返回 null，由调用方跳过并记录日志。
 */
export function buildEntry(input: BuildEntryInput): IndexEntry | null {
  const { bookId, kind, book, directory, publicBaseUrl, sizeBytes } = input;
  if (!bookId || !book || typeof book !== "object") return null;

  const pages = book.pages;
  if (!Array.isArray(pages) || pages.length === 0) return null;

  const dir = normalizeDirectory(directory);
  const bookSegment = encodeURIComponent(bookId);
  const subdir = subdirectoryOf(kind);
  const coverFileName = input.coverFileName?.trim() ?? "";
  const title =
    typeof book.title === "string" && book.title.trim()
      ? book.title.trim()
      : bookId;
  const updatedAt =
    typeof input.updatedAt === "string" && input.updatedAt
      ? input.updatedAt
      : new Date().toISOString();
  const declaredMinutes =
    typeof book.estimatedMinutes === "number" &&
    Number.isFinite(book.estimatedMinutes) &&
    book.estimatedMinutes > 0
      ? Math.trunc(book.estimatedMinutes)
      : null;

  const entry: IndexEntry = {
    id: bookId,
    title,
    mode: kind,
    coverUrl: coverFileName
      ? joinUrl(publicBaseUrl, dir, subdir, bookSegment, coverFileName)
      : "",
    bookUrl: joinUrl(publicBaseUrl, dir, subdir, bookSegment, "book.json"),
    estimatedMinutes: declaredMinutes ?? estimateMinutes(pages),
    sizeBytes:
      Number.isFinite(sizeBytes) && sizeBytes >= 0
        ? Math.trunc(sizeBytes)
        : 0,
    updatedAt,
    // 文本没有烧进图片：绘本版的文字与图片分离，文字版则根本没有图片
    textInImage: false,
  };

  if (kind === "pictureBook") {
    entry.zipUrl = joinUrl(publicBaseUrl, dir, subdir, bookSegment, "images.zip");
  }

  if (typeof book.category === "string" && book.category.trim()) {
    entry.category = book.category.trim();
  }

  return entry;
}

function isIndexEntry(value: unknown): value is IndexEntry {
  if (!value || typeof value !== "object") return false;
  const entry = value as Record<string, unknown>;
  if (
    typeof entry.id !== "string" ||
    entry.id.length === 0 ||
    typeof entry.title !== "string" ||
    typeof entry.coverUrl !== "string" ||
    typeof entry.bookUrl !== "string" ||
    entry.bookUrl.length === 0 ||
    typeof entry.estimatedMinutes !== "number" ||
    typeof entry.sizeBytes !== "number" ||
    typeof entry.updatedAt !== "string" ||
    typeof entry.textInImage !== "boolean"
  ) {
    return false;
  }
  if (entry.category !== undefined && typeof entry.category !== "string") {
    return false;
  }

  if (entry.mode === "textOnly") {
    // 文字版没有图片包；带 zipUrl 的旧结构也允许读入，但不算合法文字版
    return entry.zipUrl === undefined;
  }
  if (entry.mode === "pictureBook") {
    return typeof entry.zipUrl === "string" && entry.zipUrl.length > 0;
  }
  return false;
}

/** 把 R2 上可能损坏的 index.json 收敛成可继续读写的结构。 */
export function normalizeIndex(value: unknown): IndexFile {
  if (!value || typeof value !== "object") return { books: [] };
  const books = (value as { books?: unknown }).books;
  if (!Array.isArray(books)) return { books: [] };
  return { books: books.filter(isIndexEntry) };
}

export function sortEntries(entries: IndexEntry[]): IndexEntry[] {
  return [...entries].sort((left, right) => left.id.localeCompare(right.id));
}

/** 幂等 upsert：同一个 id 重复写入只会保留一条。 */
export function upsertEntry(
  index: IndexFile | null | undefined,
  entry: IndexEntry,
): IndexFile {
  const books = (index?.books ?? []).filter((item) => item.id !== entry.id);
  books.push(entry);
  return { books: sortEntries(books) };
}

/** 全量重建：索引只包含本次扫描到的书，已删除的书自然被移除。 */
export function replaceEntries(entries: IndexEntry[]): IndexFile {
  const byId = new Map<string, IndexEntry>();
  for (const entry of entries) {
    byId.set(entry.id, entry);
  }
  return { books: sortEntries([...byId.values()]) };
}
