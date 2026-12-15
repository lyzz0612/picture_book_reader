import { describe, expect, it } from "vitest";

import {
  PICTURE_BOOKS_SUBDIR,
  TEXT_BOOKS_SUBDIR,
  buildEntry,
  estimateMinutes,
  normalizeDirectory,
  normalizeIndex,
  parseBookKey,
  replaceEntries,
  subdirectoryOf,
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
    coverUrl: `${publicBaseUrl}/${directory}/${PICTURE_BOOKS_SUBDIR}/book-1/cover.webp`,
    bookUrl: `${publicBaseUrl}/${directory}/${PICTURE_BOOKS_SUBDIR}/book-1/book.json`,
    zipUrl: `${publicBaseUrl}/${directory}/${PICTURE_BOOKS_SUBDIR}/book-1/images.zip`,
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

describe("subdirectoryOf", () => {
  it("文本故事与绘本分别落在 text-books / pictures", () => {
    expect(subdirectoryOf("textOnly")).toBe("text-books");
    expect(subdirectoryOf("pictureBook")).toBe("pictures");
  });
});

describe("parseBookKey", () => {
  it("识别两个子目录下的 book.json", () => {
    expect(
      parseBookKey(`${directory}/${TEXT_BOOKS_SUBDIR}/abc/book.json`, directory),
    ).toEqual({ kind: "textOnly", bookId: "abc" });
    expect(
      parseBookKey(
        `${directory}/${PICTURE_BOOKS_SUBDIR}/abc/book.json`,
        directory,
      ),
    ).toEqual({ kind: "pictureBook", bookId: "abc" });
  });

  it("拒绝 index.json、未知子目录、旧扁平路径、更深层级和其它目录", () => {
    expect(parseBookKey(`${directory}/index.json`, directory)).toBeNull();
    expect(
      parseBookKey(`${directory}/others/abc/book.json`, directory),
    ).toBeNull();
    expect(parseBookKey(`${directory}/abc/book.json`, directory)).toBeNull();
    expect(
      parseBookKey(
        `${directory}/${TEXT_BOOKS_SUBDIR}/abc/nested/book.json`,
        directory,
      ),
    ).toBeNull();
    expect(
      parseBookKey(`other/${TEXT_BOOKS_SUBDIR}/abc/book.json`, directory),
    ).toBeNull();
    expect(
      parseBookKey(`${directory}/${TEXT_BOOKS_SUBDIR}/book.json`, directory),
    ).toBeNull();
  });
});

describe("estimateMinutes", () => {
  it("按 300 字符向上取整并限制在 1–60", () => {
    expect(estimateMinutes([])).toBe(1);
    expect(estimateMinutes([{ text: "字".repeat(300) }])).toBe(1);
    expect(estimateMinutes([{ text: "字".repeat(301) }])).toBe(2);
    expect(estimateMinutes([{ text: "字".repeat(100_000) }])).toBe(60);
  });

  it("也统计文字版 segments 里的字数", () => {
    expect(
      estimateMinutes([
        { segments: [{ text: "字".repeat(200) }, { text: "字".repeat(101) }] },
      ]),
    ).toBe(2);
  });
});

describe("buildEntry", () => {
  it("绘本版：生成绝对 URL、zipUrl 与字数估算", () => {
    const entry = buildEntry({
      bookId: "book-1",
      kind: "pictureBook",
      book: book([
        { kind: "inner", page: 1, text: "字".repeat(301), image: "page-01.webp" },
      ]),
      directory,
      publicBaseUrl: `${publicBaseUrl}/`,
      updatedAt: "2026-12-15T11:00:00.000Z",
      sizeBytes: 1234567,
      coverFileName: "cover.webp",
    });

    expect(entry).toEqual({
      id: "book-1",
      title: "小兔子的冒险",
      mode: "pictureBook",
      coverUrl: `${publicBaseUrl}/${directory}/${PICTURE_BOOKS_SUBDIR}/book-1/cover.webp`,
      bookUrl: `${publicBaseUrl}/${directory}/${PICTURE_BOOKS_SUBDIR}/book-1/book.json`,
      zipUrl: `${publicBaseUrl}/${directory}/${PICTURE_BOOKS_SUBDIR}/book-1/images.zip`,
      estimatedMinutes: 2,
      sizeBytes: 1234567,
      updatedAt: "2026-12-15T11:00:00.000Z",
      textInImage: false,
    });
  });

  it("文字版：没有 zipUrl，封面可缺省，并带上分类与声明时长", () => {
    const entry = buildEntry({
      bookId: "story-1",
      kind: "textOnly",
      book: {
        title: "白雪公主",
        category: "foreignFable",
        estimatedMinutes: 11,
        pages: [{ segments: [{ text: "很久很久以前" }] }],
      },
      directory,
      publicBaseUrl,
      updatedAt: "2026-12-15T11:00:00.000Z",
      sizeBytes: 2048,
    });

    expect(entry).toEqual({
      id: "story-1",
      title: "白雪公主",
      mode: "textOnly",
      coverUrl: "",
      bookUrl: `${publicBaseUrl}/${directory}/${TEXT_BOOKS_SUBDIR}/story-1/book.json`,
      estimatedMinutes: 11,
      sizeBytes: 2048,
      updatedAt: "2026-12-15T11:00:00.000Z",
      textInImage: false,
      category: "foreignFable",
    });
    expect(entry?.zipUrl).toBeUndefined();
  });

  it("文字版有封面时拼出 coverUrl", () => {
    const entry = buildEntry({
      bookId: "story-2",
      kind: "textOnly",
      book: { pages: [{ segments: [{ text: "x" }] }] },
      directory,
      publicBaseUrl,
      updatedAt: "2026-12-15T11:00:00.000Z",
      sizeBytes: 1,
      coverFileName: "cover.png",
    });
    expect(entry?.coverUrl).toBe(
      `${publicBaseUrl}/${directory}/${TEXT_BOOKS_SUBDIR}/story-2/cover.png`,
    );
  });

  it("title 为空时回退 bookId", () => {
    const entry = buildEntry({
      bookId: "book-2",
      kind: "pictureBook",
      book: { pages: [{ text: "x" }], title: "   " },
      directory,
      publicBaseUrl,
      updatedAt: "2026-12-15T11:00:00.000Z",
      sizeBytes: 1,
      coverFileName: "cover.webp",
    });
    expect(entry?.title).toBe("book-2");
  });

  it("缺少 pages 或没有页面时返回 null", () => {
    expect(
      buildEntry({
        bookId: "book-3",
        kind: "pictureBook",
        book: {},
        directory,
        publicBaseUrl,
        updatedAt: "2026-12-15T11:00:00.000Z",
        sizeBytes: 1,
      }),
    ).toBeNull();
    expect(
      buildEntry({
        bookId: "book-4",
        kind: "textOnly",
        book: { pages: [] },
        directory,
        publicBaseUrl,
        updatedAt: "2026-12-15T11:00:00.000Z",
        sizeBytes: 1,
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
      coverUrl: `${publicBaseUrl}/${directory}/${PICTURE_BOOKS_SUBDIR}/book-0/cover.webp`,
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
    const textEntry = entryFor({
      id: "story-1",
      mode: "textOnly",
      coverUrl: "",
      zipUrl: undefined,
    });
    const normalized = normalizeIndex({
      books: [
        entryFor(),
        textEntry,
        { id: "", mode: "pictureBook" },
        entryFor({ id: "no-zip", zipUrl: undefined }),
        null,
      ],
    });
    expect(normalized.books.map((item) => item.id)).toEqual(["book-1", "story-1"]);
    expect(normalizeIndex("oops")).toEqual({ books: [] });
  });
});
