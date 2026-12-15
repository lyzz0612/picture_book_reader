/**
 * index.json 的纯函数部分：解析对象 key、构建条目、合并与排序。
 * 抽出来是为了能在不启动 Worker 运行时的情况下做单元测试。
 */

export interface BookJson {
  id?: unknown;
  title?: unknown;
  summary?: unknown;
  cover?: unknown;
  pages?: unknown;
}

export interface IndexEntry {
  id: string;
  title: string;
  mode: "pictureBook";
  coverUrl: string;
  bookUrl: string;
  zipUrl: string;
  estimatedMinutes: number;
  sizeBytes: number;
  updatedAt: string;
  textInImage: false;
}

export interface IndexFile {
  books: IndexEntry[];
}

export interface BuildEntryInput {
  bookId: string;
  book: BookJson;
  directory: string;
  publicBaseUrl: string;
  updatedAt: string;
  sizeBytes: number;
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
 * 只接受 `<directory>/<bookId>/book.json`，返回 bookId。
 * 其它对象（包括 `index.json`、更深层级）一律返回 null。
 */
export function parseBookKey(key: string, directory: string): string | null {
  const prefix = `${normalizeDirectory(directory)}/`;
  if (!key.startsWith(prefix)) return null;

  const segments = key.slice(prefix.length).split("/");
  if (segments.length !== 2 || segments[1] !== "book.json") return null;

  const bookId = segments[0];
  if (!bookId || bookId === "." || bookId === "..") return null;
  return bookId;
}

/** ceil(totalChars / 300)，限制在 1–60。 */
export function estimateMinutes(pages: unknown): number {
  let totalChars = 0;
  if (Array.isArray(pages)) {
    for (const page of pages) {
      if (!page || typeof page !== "object") continue;
      const text = (page as { text?: unknown }).text;
      if (typeof text === "string") {
        totalChars += Array.from(text.trim()).length;
      }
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
  const { bookId, book, directory, publicBaseUrl, sizeBytes } = input;
  if (!bookId || !book || typeof book !== "object") return null;

  const pages = book.pages;
  if (!Array.isArray(pages) || pages.length === 0) return null;

  const dir = normalizeDirectory(directory);
  const bookSegment = encodeURIComponent(bookId);
  const title =
    typeof book.title === "string" && book.title.trim()
      ? book.title.trim()
      : bookId;
  const updatedAt =
    typeof input.updatedAt === "string" && input.updatedAt
      ? input.updatedAt
      : new Date().toISOString();

  return {
    id: bookId,
    title,
    mode: "pictureBook",
    coverUrl: joinUrl(publicBaseUrl, dir, bookSegment, "cover.webp"),
    bookUrl: joinUrl(publicBaseUrl, dir, bookSegment, "book.json"),
    zipUrl: joinUrl(publicBaseUrl, dir, bookSegment, "images.zip"),
    estimatedMinutes: estimateMinutes(pages),
    sizeBytes:
      Number.isFinite(sizeBytes) && sizeBytes >= 0
        ? Math.trunc(sizeBytes)
        : 0,
    updatedAt,
    textInImage: false,
  };
}

function isIndexEntry(value: unknown): value is IndexEntry {
  if (!value || typeof value !== "object") return false;
  const entry = value as Record<string, unknown>;
  return (
    typeof entry.id === "string" &&
    entry.id.length > 0 &&
    typeof entry.title === "string" &&
    entry.mode === "pictureBook" &&
    typeof entry.coverUrl === "string" &&
    typeof entry.bookUrl === "string" &&
    typeof entry.zipUrl === "string" &&
    typeof entry.estimatedMinutes === "number" &&
    typeof entry.sizeBytes === "number" &&
    typeof entry.updatedAt === "string" &&
    entry.textInImage === false
  );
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
