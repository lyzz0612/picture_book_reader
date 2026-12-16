/**
 * index.json 的纯函数部分：解析对象 key、构建条目、合并与排序。
 * 抽出来是为了能在不启动 Worker 运行时的情况下做单元测试。
 */

export interface BookJson {
  id?: unknown;
  title?: unknown;
  summary?: unknown;
  cover?: unknown;
  coverPath?: unknown;
  pages?: unknown;
  /** 分类名（单值）；缺失、空串或非字符串都按未分类处理。 */
  category?: unknown;
}

/**
 * 绘本包格式：
 * - `zip`：旧格式，内页图片打在 `images.zip` 里；
 * - `images`：新格式，内页图片（`page-01.webp` 等）与 `book.json` 平铺同级。
 */
export type BookFormat = "zip" | "images";

export type BookMode = "pictureBook" | "textOnly";

export interface IndexEntry {
  /** 优先取 book.json 的合法 id，缺失或不合法时回落到目录名。 */
  id: string;
  title: string;
  mode: BookMode;
  /** 仅绘本版有值；文字版没有阅读包格式。 */
  format?: BookFormat;
  /** 文字版封面可选，缺失时省略。 */
  coverUrl?: string;
  /** 分类名（单值）；未分类时省略，App 按「未分类」展示。 */
  category?: string;
  bookUrl: string;
  /** 仅 `zip` 格式有值；直传图片与文字版省略。 */
  zipUrl?: string;
  estimatedMinutes: number;
  sizeBytes: number;
  updatedAt: string;
  /** 绘本版为 false；文字版为 true。 */
  textInImage: boolean;
}

export interface IndexFile {
  books: IndexEntry[];
}

export interface BuildEntryInput {
  /** 相对 DIRECTORY 的书目录，如 `book-1` 或 `pictures/book-1`。 */
  bookPath: string;
  book: BookJson;
  directory: string;
  publicBaseUrl: string;
  updatedAt: string;
  sizeBytes: number;
  format: BookFormat;
}

export interface BuildTextEntryInput {
  /** 相对 DIRECTORY 的书目录，如 `text-books/book-1`。 */
  bookPath: string;
  book: BookJson;
  directory: string;
  publicBaseUrl: string;
  updatedAt: string;
  sizeBytes: number;
  /** 已验证存在的封面文件名；没有封面时传 null 或省略。 */
  coverName?: string | null;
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
 * 接受 `<directory>/<bookId>/book.json`（zip 格式）、
 * `<directory>/pictures/<bookId>/book.json`（直传图片格式）与
 * `<directory>/text-books/<bookId>/book.json`（文字版），
 * 返回相对 DIRECTORY 的书目录（如 `book-1`、`pictures/book-1`）。
 * 其它对象（包括 `index.json`、更深层级）一律返回 null。
 */
export function parseBookKey(key: string, directory: string): string | null {
  const prefix = `${normalizeDirectory(directory)}/`;
  if (!key.startsWith(prefix)) return null;

  const segments = key.slice(prefix.length).split("/");
  let bookPath: string | null = null;

  if (segments.length === 2 && segments[1] === "book.json") {
    bookPath = segments[0] ?? null;
  } else if (
    segments.length === 3 &&
    (segments[0] === "pictures" || segments[0] === "text-books") &&
    segments[2] === "book.json"
  ) {
    bookPath = segments[1] ? `${segments[0]}/${segments[1]}` : null;
  }

  if (!bookPath) return null;
  const bookId = bookPath.split("/").pop();
  if (!bookId || bookId === "." || bookId === "..") return null;
  return bookPath;
}

/** ceil(totalChars / 300)，限制在 1–60。文字版正文在 `segments[].text` 里。 */
export function estimateMinutes(pages: unknown): number {
  let totalChars = 0;
  if (Array.isArray(pages)) {
    for (const page of pages) {
      if (!page || typeof page !== "object") continue;
      const record = page as { text?: unknown; segments?: unknown };
      if (typeof record.text === "string") {
        totalChars += Array.from(record.text.trim()).length;
      } else if (Array.isArray(record.segments)) {
        for (const segment of record.segments) {
          if (!segment || typeof segment !== "object") continue;
          const text = (segment as { text?: unknown }).text;
          if (typeof text === "string") {
            totalChars += Array.from(text.trim()).length;
          }
        }
      }
    }
  }
  return Math.min(60, Math.max(1, Math.ceil(totalChars / 300)));
}

/**
 * book.json 的 `category` 只接受非空字符串；其它类型（含数字、对象、null）
 * 一律视为未分类，由调用方省略该字段，不影响整本书收录。
 */
export function normalizeCategory(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  return trimmed.length > 0 ? trimmed : null;
}

/** `pages[].image` 引用的内页图片文件名，去重并保持原顺序。 */
export function referencedPageImages(pages: unknown): string[] {
  if (!Array.isArray(pages)) return [];
  const names = new Set<string>();
  for (const page of pages) {
    if (!page || typeof page !== "object") continue;
    const image = (page as { image?: unknown }).image;
    if (typeof image !== "string") continue;
    const name = image.trim();
    if (name) names.add(name);
  }
  return [...names];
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
 * book.json 的 id 只接受字母、数字、下划线与连字符（UUID 也在此范围内）；
 * 含中文、斜杠、空白等其它字符时视为不合法，由调用方回落到目录名。
 */
const BOOK_ID_PATTERN = /^[A-Za-z0-9_-]+$/;

function preferredBookId(value: unknown, fallback: string): string {
  if (typeof value !== "string") return fallback;
  const trimmed = value.trim();
  return BOOK_ID_PATTERN.test(trimmed) ? trimmed : fallback;
}

/**
 * 由 book.json 构建索引条目；缺少页面等结构性问题返回 null，由调用方跳过并记录日志。
 */
export function buildEntry(input: BuildEntryInput): IndexEntry | null {
  const { bookPath, book, directory, publicBaseUrl, sizeBytes, format } = input;
  const pathSegments = bookPath
    .split("/")
    .filter((segment) => segment.length > 0);
  const directoryId = pathSegments[pathSegments.length - 1];
  if (!directoryId || !book || typeof book !== "object") return null;

  const pages = book.pages;
  if (!Array.isArray(pages) || pages.length === 0) return null;

  const dir = normalizeDirectory(directory);
  const urlPath = pathSegments.map((segment) => encodeURIComponent(segment));
  const bookId = preferredBookId(book.id, directoryId);
  const title =
    typeof book.title === "string" && book.title.trim()
      ? book.title.trim()
      : directoryId;
  const category = normalizeCategory(book.category);
  const updatedAt =
    typeof input.updatedAt === "string" && input.updatedAt
      ? input.updatedAt
      : new Date().toISOString();

  return {
    id: bookId,
    title,
    mode: "pictureBook",
    format,
    coverUrl: joinUrl(publicBaseUrl, dir, ...urlPath, "cover.webp"),
    ...(category ? { category } : {}),
    bookUrl: joinUrl(publicBaseUrl, dir, ...urlPath, "book.json"),
    ...(format === "zip"
      ? { zipUrl: joinUrl(publicBaseUrl, dir, ...urlPath, "images.zip") }
      : {}),
    estimatedMinutes: estimateMinutes(pages),
    sizeBytes:
      Number.isFinite(sizeBytes) && sizeBytes >= 0
        ? Math.trunc(sizeBytes)
        : 0,
    updatedAt,
    textInImage: false,
  };
}

/**
 * 由文字版 book.json 构建索引条目；缺少页面返回 null。
 * 文字版没有 zipUrl / format，封面存在时才输出 coverUrl。
 */
export function buildTextEntry(input: BuildTextEntryInput): IndexEntry | null {
  const { bookPath, book, directory, publicBaseUrl, sizeBytes, coverName } =
    input;
  const pathSegments = bookPath
    .split("/")
    .filter((segment) => segment.length > 0);
  const directoryId = pathSegments[pathSegments.length - 1];
  if (!directoryId || !book || typeof book !== "object") return null;

  const pages = book.pages;
  if (!Array.isArray(pages) || pages.length === 0) return null;

  const dir = normalizeDirectory(directory);
  const urlPath = pathSegments.map((segment) => encodeURIComponent(segment));
  const bookId = preferredBookId(book.id, directoryId);
  const title =
    typeof book.title === "string" && book.title.trim()
      ? book.title.trim()
      : directoryId;
  const category = normalizeCategory(book.category);
  const updatedAt =
    typeof input.updatedAt === "string" && input.updatedAt
      ? input.updatedAt
      : new Date().toISOString();
  const coverUrl =
    typeof coverName === "string" && coverName
      ? joinUrl(publicBaseUrl, dir, ...urlPath, encodeURIComponent(coverName))
      : null;

  return {
    id: bookId,
    title,
    mode: "textOnly",
    ...(coverUrl ? { coverUrl } : {}),
    ...(category ? { category } : {}),
    bookUrl: joinUrl(publicBaseUrl, dir, ...urlPath, "book.json"),
    estimatedMinutes: estimateMinutes(pages),
    sizeBytes:
      Number.isFinite(sizeBytes) && sizeBytes >= 0
        ? Math.trunc(sizeBytes)
        : 0,
    updatedAt,
    textInImage: true,
  };
}

function isIndexEntry(value: unknown): value is IndexEntry {
  if (!value || typeof value !== "object") return false;
  const entry = value as Record<string, unknown>;
  const modeValid = entry.mode === "pictureBook" || entry.mode === "textOnly";
  const formatValid =
    entry.format === undefined ||
    entry.format === "zip" ||
    entry.format === "images";
  const coverUrlValid =
    entry.coverUrl === undefined || typeof entry.coverUrl === "string";
  const zipUrlValid =
    entry.zipUrl === undefined || typeof entry.zipUrl === "string";
  const categoryValid =
    entry.category === undefined || typeof entry.category === "string";
  return (
    typeof entry.id === "string" &&
    entry.id.length > 0 &&
    typeof entry.title === "string" &&
    modeValid &&
    formatValid &&
    coverUrlValid &&
    categoryValid &&
    typeof entry.bookUrl === "string" &&
    zipUrlValid &&
    typeof entry.estimatedMinutes === "number" &&
    typeof entry.sizeBytes === "number" &&
    typeof entry.updatedAt === "string" &&
    typeof entry.textInImage === "boolean"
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
