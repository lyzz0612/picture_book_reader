import { describe, expect, it } from "vitest";

import {
  buildEntry,
  estimateMinutes,
  normalizeDirectory,
  normalizeIndex,
  parseBookKey,
  referencedPageImages,
  replaceEntries,
  upsertEntry,
  type IndexEntry,
} from "../src/index-builder";

const directory = "picture-book/books";
const publicBaseUrl = "https://r2.skyup.top";

function book(pages: unknown[]) {
  return {
    id: "book-1",
    title: "小兔子的冒险",
    summary: "",
    cover: "cover.webp",
    pages,
  };
}

function entryFor(overrides: Partial<IndexEntry> = {}): IndexEntry {
  return {
    id: "book-1",
    title: "小兔子的冒险",
    mode: "pictureBook",
    format: "zip",
    coverUrl: `${publicBaseUrl}/${directory}/book-1/cover.webp`,
    bookUrl: `${publicBaseUrl}/${directory}/book-1/book.json`,
    zipUrl: `${publicBaseUrl}/${directory}/book-1/images.zip`,
    estimatedMinutes: 1,
    sizeBytes: 10,
    updatedAt: "2026-12-15T11:00:00.000Z",
    textInImage: false,
    ...overrides,
  };
}

describe("normalizeDirectory", () => {
  it("去掉两侧斜杠并保留目录层级", () => {
    expect(normalizeDirectory("/picture-book/books/")).toBe(
      "picture-book/books",
    );
  });

  it("空目录直接报错，避免拼出错误 key", () => {
    expect(() => normalizeDirectory("  ")).toThrow(/DIRECTORY/);
  });
});

describe("parseBookKey", () => {
  it("只接受 <directory>/<bookId>/book.json", () => {
    expect(parseBookKey(`${directory}/abc/book.json`, directory)).toBe("abc");
  });

  it("接受 <directory>/pictures/<bookId>/book.json 并返回相对书目录", () => {
    expect(
      parseBookKey(`${directory}/pictures/abc/book.json`, directory),
    ).toBe("pictures/abc");
  });

  it("拒绝 index.json、text-books、深层路径和其它目录", () => {
    expect(parseBookKey(`${directory}/index.json`, directory)).toBeNull();
    expect(
      parseBookKey(`${directory}/abc/nested/book.json`, directory),
    ).toBeNull();
    expect(
      parseBookKey(`${directory}/text-books/abc/book.json`, directory),
    ).toBeNull();
    expect(parseBookKey(`other/abc/book.json`, directory)).toBeNull();
  });
});

describe("estimateMinutes", () => {
  it("按 300 字符向上取整并限制在 1–60", () => {
    expect(estimateMinutes([])).toBe(1);
    expect(estimateMinutes([{ text: "字".repeat(300) }])).toBe(1);
    expect(estimateMinutes([{ text: "字".repeat(301) }])).toBe(2);
    expect(estimateMinutes([{ text: "字".repeat(100_000) }])).toBe(60);
  });
});

describe("referencedPageImages", () => {
  it("提取 pages[].image、去重并忽略空值", () => {
    expect(
      referencedPageImages([
        { image: "page-01.webp" },
        { image: " page-02.webp " },
        { image: "page-01.webp" },
        { text: "没有图片" },
        null,
      ]),
    ).toEqual(["page-01.webp", "page-02.webp"]);
    expect(referencedPageImages(undefined)).toEqual([]);
  });
});

describe("buildEntry", () => {
  it("zip 格式生成绝对 URL、固定字段和字数估算", () => {
    const entry = buildEntry({
      bookPath: "book-1",
      book: book([{ kind: "inner", page: 1, text: "字".repeat(301), image: "page-01.webp" }]),
      directory,
      publicBaseUrl: `${publicBaseUrl}/`,
      updatedAt: "2026-12-15T11:00:00.000Z",
      sizeBytes: 1234567,
      format: "zip",
    });

    expect(entry).toEqual({
      id: "book-1",
      title: "小兔子的冒险",
      mode: "pictureBook",
      format: "zip",
      coverUrl: `${publicBaseUrl}/${directory}/book-1/cover.webp`,
      bookUrl: `${publicBaseUrl}/${directory}/book-1/book.json`,
      zipUrl: `${publicBaseUrl}/${directory}/book-1/images.zip`,
      estimatedMinutes: 2,
      sizeBytes: 1234567,
      updatedAt: "2026-12-15T11:00:00.000Z",
      textInImage: false,
    });
  });

  it("直传图片格式省略 zipUrl，并按 pictures/<bookId> 拼 URL", () => {
    const entry = buildEntry({
      bookPath: "pictures/book-9",
      book: book([{ page: 1, text: "字".repeat(301), image: "page-01.webp" }]),
      directory,
      publicBaseUrl,
      updatedAt: "2026-12-15T11:00:00.000Z",
      sizeBytes: 2048,
      format: "images",
    });

    expect(entry).toEqual({
      id: "book-9",
      title: "小兔子的冒险",
      mode: "pictureBook",
      format: "images",
      coverUrl: `${publicBaseUrl}/${directory}/pictures/book-9/cover.webp`,
      bookUrl: `${publicBaseUrl}/${directory}/pictures/book-9/book.json`,
      estimatedMinutes: 2,
      sizeBytes: 2048,
      updatedAt: "2026-12-15T11:00:00.000Z",
      textInImage: false,
    });
    expect(entry).not.toHaveProperty("zipUrl");
  });

  it("title 为空时回退 bookId", () => {
    const entry = buildEntry({
      bookPath: "book-2",
      book: { pages: [{ text: "x" }], title: "   " },
      directory,
      publicBaseUrl,
      updatedAt: "2026-12-15T11:00:00.000Z",
      sizeBytes: 1,
      format: "zip",
    });
    expect(entry?.title).toBe("book-2");
  });

  it("缺少 pages 或没有页面时返回 null", () => {
    expect(
      buildEntry({
        bookPath: "book-3",
        book: {},
        directory,
        publicBaseUrl,
        updatedAt: "2026-12-15T11:00:00.000Z",
        sizeBytes: 1,
        format: "zip",
      }),
    ).toBeNull();
    expect(
      buildEntry({
        bookPath: "book-4",
        book: { pages: [] },
        directory,
        publicBaseUrl,
        updatedAt: "2026-12-15T11:00:00.000Z",
        sizeBytes: 1,
        format: "zip",
      }),
    ).toBeNull();
  });
});

describe("index merge", () => {
  it("同一事件重复消费不会产生重复条目", () => {
    const entry = entryFor();
    const once = upsertEntry({ books: [] }, entry);
    const twice = upsertEntry(once, entry);
    expect(twice.books).toHaveLength(1);
  });

  it("upsert 会替换同 id 的旧内容并保持 id 排序", () => {
    const first = entryFor();
    const second = entryFor({
      id: "book-0",
      title: "另一本",
      coverUrl: `${publicBaseUrl}/${directory}/book-0/cover.webp`,
    });
    const index = upsertEntry(upsertEntry({ books: [] }, first), second);
    expect(index.books.map((item) => item.id)).toEqual(["book-0", "book-1"]);

    const updated = upsertEntry(index, entryFor({ title: "新标题" }));
    expect(updated.books).toHaveLength(2);
    expect(updated.books.find((item) => item.id === "book-1")?.title).toBe(
      "新标题",
    );
  });

  it("全量重建只保留本次扫描结果，移除已删除的书", () => {
    const index = replaceEntries([entryFor(), entryFor({ id: "book-2" })]);
    expect(index.books.map((item) => item.id)).toEqual(["book-1", "book-2"]);

    const rebuilt = replaceEntries([entryFor({ id: "book-1" })]);
    expect(rebuilt.books.map((item) => item.id)).toEqual(["book-1"]);
  });

  it("损坏的 index.json 会过滤掉不合法条目", () => {
    const normalized = normalizeIndex({
      books: [entryFor(), { id: "", mode: "pictureBook" }, null],
    });
    expect(normalized.books).toHaveLength(1);
    expect(normalizeIndex("oops")).toEqual({ books: [] });
  });

  it("保留直传图片条目（无 zipUrl）与缺少 format 的旧条目", () => {
    const imagesEntry = entryFor({
      id: "book-9",
      format: "images",
      zipUrl: undefined,
      coverUrl: `${publicBaseUrl}/${directory}/pictures/book-9/cover.webp`,
      bookUrl: `${publicBaseUrl}/${directory}/pictures/book-9/book.json`,
    });
    const legacy: Record<string, unknown> = { ...entryFor({ id: "book-8" }) };
    delete legacy.format;

    const normalized = normalizeIndex({ books: [imagesEntry, legacy] });
    expect(normalized.books.map((item) => item.id)).toEqual(["book-9", "book-8"]);
  });

  it("过滤未知 format 的条目", () => {
    const normalized = normalizeIndex({
      books: [{ ...entryFor(), format: "unknown" }],
    });
    expect(normalized.books).toHaveLength(0);
  });
});
