/* Markdown -> Telegram HTML, executed locally by JavaScriptCore (or Node for debugging).
 * Only our renderer emits HTML. Source HTML is always literal text, never trusted markup.
 * The result contains independently valid HTML chunks and matching plain-text fallbacks.
 */
function telegramFormat(markdown, limit = 4000) {
    limit = Math.max(2, Math.min(4000, limit));
    const escape = text => text.replace(/&/g, "&amp;").replace(/</g, "&lt;")
        .replace(/>/g, "&gt;").replace(/"/g, "&quot;");
    const entities = {amp: "&", lt: "<", gt: ">", quot: '"', apos: "'", nbsp: "\u00a0",
        copy: "©", reg: "®", mdash: "—", ndash: "–", hellip: "…"};
    const decode = text => text.replace(/&(#x[\da-f]+|#\d+|[a-z]+);/gi, (all, entity) => {
        if (entity[0] !== "#") return entities[entity] ?? all;
        const number = entity[1].toLowerCase() === "x" ? parseInt(entity.slice(2), 16) : Number(entity.slice(1));
        return number > 0 && number <= 0x10ffff && !(number >= 0xd800 && number <= 0xdfff)
            ? String.fromCodePoint(number) : "�";
    });
    const tag = (name, attributes = "") => ({open: `<${name}${attributes}>`, close: `</${name}>`, name});
    let runs = [];
    function append(text, tags = []) {
        text = String(text).replace(/[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]/g, "");
        if (text) runs.push({text, tags});
    }
    function trimEnd() {
        while (runs.length) {
            const last = runs[runs.length - 1];
            // Whitespace inside code is meaningful.
            if (last.tags.some(t => t.name === "pre" || t.name === "code")) break;
            last.text = last.text.replace(/\s+$/, "");
            if (last.text) break;
            runs.pop();
        }
    }
    function styled(tags, name) {
        return tags.some(t => t.name === name) ? tags : [...tags, tag(name)];
    }
    function safeHref(href) {
        const value = decode(href || "").trim();
        // Files/relative paths remain readable, without creating invalid Telegram entities.
        if (/^(https?:\/\/|tg:\/\/|mailto:)/i.test(value) && !/[\x00-\x20<>"\\]/.test(value)) return value;
        return null;
    }
    function inline(tokens, tags = [], depth = 0) {
        if (depth > 80) throw new Error("Markdown nesting limit");
        for (const t of tokens || []) {
            switch (t.type) {
            case "strong": inline(t.tokens, styled(tags, "b"), depth + 1); break;
            case "em": inline(t.tokens, styled(tags, "i"), depth + 1); break;
            case "del": inline(t.tokens, styled(tags, "s"), depth + 1); break;
            case "codespan": append(t.text, [tag("code")]); break;
            case "br": append("\n", tags); break;
            case "link": case "image": {
                const href = safeHref(t.href);
                const linkTags = tags.filter(t => t.name !== "a");
                if (href) linkTags.push(tag("a", ` href="${escape(href)}"`));
                if (t.tokens?.length) inline(t.tokens, href ? linkTags : tags, depth + 1);
                else append(t.text || t.href, href ? linkTags : tags);
                // Keep local file paths and unsupported schemes visible instead of dropping them.
                if (!href && t.href && t.href !== t.text) append(` (${t.href})`, tags);
                break;
            }
            case "html": case "escape": append(t.text, tags); break;
            default:
                if (t.tokens) inline(t.tokens, tags, depth + 1);
                else append(t.type === "text" && !t.escaped ? decode(t.raw ?? t.text) : (t.text ?? t.raw ?? ""), tags);
            }
        }
    }
    function cellText(cell) {
        const saved = runs;
        runs = [];
        inline(cell.tokens);
        const result = runs.map(r => r.text).join("").replace(/\n/g, " ");
        runs = saved;
        return result;
    }
    function blocks(tokens, tags = [], depth = 0) {
        if (depth > 40) throw new Error("Markdown nesting limit");
        for (const t of tokens || []) {
            switch (t.type) {
            case "space": case "def": case "checkbox": break;
            case "heading": inline(t.tokens, styled(tags, "b")); append("\n\n"); break;
            case "paragraph": inline(t.tokens, tags); append("\n\n"); break;
            case "text": inline(t.tokens || [t], tags); append("\n"); break;
            case "code": {
                const language = (t.lang || "").split(/\s/)[0];
                const codeTags = [tag("pre")];
                if (/^[a-zA-Z0-9_+.-]{1,40}$/.test(language)) codeTags.push(tag("code", ` class="language-${language}"`));
                append(t.text, codeTags); append("\n\n"); break;
            }
            case "blockquote":
                blocks(t.tokens, styled(tags, "blockquote"), depth + 1); break;
            case "list":
                for (let i = 0; i < t.items.length; i++) {
                    const item = t.items[i];
                    const bullet = item.task ? (item.checked ? "☑ " : "☐ ") : t.ordered ? `${Number(t.start) + i}. ` : "• ";
                    append("  ".repeat(depth) + bullet, tags);
                    blocks(item.tokens, tags, depth + 1);
                    trimEnd(); append("\n");
                }
                append("\n"); break;
            case "table": {
                const rows = [t.header, ...t.rows].map(row => row.map(cellText));
                const widths = t.header.map((_, i) => Math.min(40, Math.max(...rows.map(row => Array.from(row[i] || "").length))));
                const line = row => row.map((cell, i) => cell + " ".repeat(Math.max(0, widths[i] - Array.from(cell).length))).join(" | ").trimEnd();
                const table = [line(rows[0]), widths.map(w => "─".repeat(w)).join("─┼─"), ...rows.slice(1).map(line)].join("\n");
                append(table, [tag("pre")]); append("\n\n"); break;
            }
            case "hr": append("────────\n\n"); break;
            case "html": append(t.text, tags); append("\n\n"); break;
            default: append(t.raw || t.text || "", tags); append("\n\n");
            }
        }
    }
    blocks(marked.lexer(String(markdown), {gfm: true}));
    trimEnd();

    // Count UTF-16 units, preserving emoji/graphemes when they fit. No slicing of HTML/entities.
    const segmenter = typeof Intl.Segmenter === "function" ? new Intl.Segmenter(undefined, {granularity: "grapheme"}) : null;
    const chunks = [];
    let current = [], length = 0;
    function flush() {
        if (!current.length) return;
        let html = "", text = "", active = [];
        for (const run of current) {
            let shared = 0;
            while (shared < active.length && shared < run.tags.length && active[shared].open === run.tags[shared].open) shared++;
            for (let i = active.length - 1; i >= shared; i--) html += active[i].close;
            for (let i = shared; i < run.tags.length; i++) html += run.tags[i].open;
            html += escape(run.text); text += run.text; active = run.tags;
        }
        for (let i = active.length - 1; i >= 0; i--) html += active[i].close;
        // Telegram rejects messages containing only whitespace.
        if (text.trim()) chunks.push({text, html});
        current = []; length = 0;
    }
    function add(unit, tags) {
        if (length + unit.length > limit) flush();
        const last = current[current.length - 1];
        if (last && last.tags === tags) last.text += unit;
        else current.push({text: unit, tags});
        length += unit.length;
    }
    for (const run of runs) {
        const units = segmenter ? Array.from(segmenter.segment(run.text), s => s.segment) : Array.from(run.text);
        for (const unit of units) {
            if (unit.length <= limit) add(unit, run.tags);
            else for (const scalar of unit) add(scalar, run.tags);
        }
    }
    flush();
    return chunks;
}

// Optional standalone use: printf '# Title\n' | node telegram-format.js [limit]
if (typeof module !== "undefined" && module.exports) {
    var marked = require("./marked.js");
    module.exports = telegramFormat;
    if (require.main === module) {
        const input = require("node:fs").readFileSync(0, "utf8");
        process.stdout.write(JSON.stringify(telegramFormat(input, Number(process.argv[2]) || 4000)) + "\n");
    }
}
