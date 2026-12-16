// Examples/PurahMarketStarterPlugins/rss-feed-pulse/index.js
// Track 1 JS Starter Plugin: Domain-Allowlisted RSS Feed Pulse

var FEEDS = {
    hn: { id: "hn", title: "Hacker News", url: "https://hnrss.org/frontpage?count=6", icon: "flame.fill" },
    swift: { id: "swift", title: "Swift.org Blog", url: "https://www.swift.org/atom.xml", icon: "swift" }
};

function stripTags(raw) {
    return String(raw || "")
        .replace(/<!\[CDATA\[([\s\S]*?)\]\]>/g, "$1")
        .replace(/<[^>]+>/g, "")
        .replace(/&amp;/g, "&")
        .replace(/&lt;/g, "<")
        .replace(/&gt;/g, ">")
        .replace(/&quot;/g, "\"")
        .trim();
}

function parseHeadlines(xmlText) {
    var items = [];
    var itemRegex = /<(?:item|entry)[\s>]([\s\S]*?)<\/(?:item|entry)>/gi;
    var match;
    while ((match = itemRegex.exec(xmlText)) !== null && items.length < 6) {
        var block = match[1];
        var titleMatch = /<title[^>]*>([\s\S]*?)<\/title>/i.exec(block);
        var linkHrefMatch = /<link[^>]+href=["']([^"']+)["']/i.exec(block);
        var linkTextMatch = /<link[^>]*>([\s\S]*?)<\/link>/i.exec(block);
        var title = titleMatch ? stripTags(titleMatch[1]) : "Untitled";
        var link = linkHrefMatch ? linkHrefMatch[1].trim() : (linkTextMatch ? stripTags(linkTextMatch[1]) : "");
        if (title && link.indexOf("https://") === 0) {
            items.push({ title: title, url: link });
        }
    }
    return items;
}

function readState() {
    var feedId = purah.storage.get("feedId") || "hn";
    var feed = FEEDS[feedId] || FEEDS.hn;
    var filter = purah.storage.get("filter") || "";
    var items = purah.storage.get("items");
    if (!Array.isArray(items)) {
        items = [
            { title: "Welcome to Feed Pulse — tap Refresh to fetch headlines", url: "https://www.swift.org/blog/" }
        ];
    }
    return {
        feed: feed,
        filter: String(filter),
        items: items,
        lastError: purah.storage.get("lastError")
    };
}

function fetchFeed() {
    var s = readState();
    purah.http.fetch(s.feed.url, {
        method: "GET",
        timeoutMs: 9000,
        onResponse: function(resp, err) {
            if (err || !resp || !resp.ok) {
                purah.storage.set("lastError", err || ("Feed HTTP " + (resp ? resp.status : "error")));
                purah.refresh();
                return;
            }
            var parsed = parseHeadlines(resp.text || "");
            if (parsed.length > 0) {
                purah.storage.set("items", parsed);
                purah.storage.remove("lastError");
            } else {
                purah.storage.set("lastError", "No HTTPS headlines found in feed.");
            }
            purah.refresh();
        }
    });
}

module.exports = {
    headerAccessory: function(ctx) {
        var s = readState();
        return {
            text: s.items.length + " items",
            isSelected: false
        };
    },

    renderDrawer: function(ctx) {
        var s = readState();
        var needle = s.filter.toLowerCase();
        var filtered = s.items.filter(function(item) {
            return !needle || item.title.toLowerCase().indexOf(needle) !== -1;
        });

        var headlineNodes = [];
        for (var i = 0; i < filtered.length; i++) {
            headlineNodes.push({
                type: "link",
                title: filtered[i].title,
                url: filtered[i].url,
                systemIcon: "doc.text",
                tone: i === 0 ? "accent" : "neutral"
            });
            if (i + 1 < filtered.length) {
                headlineNodes.push({ type: "divider" });
            }
        }
        if (headlineNodes.length === 0) {
            headlineNodes.push({ type: "text", text: "No headlines match your filter.", style: "caption" });
        }

        return {
            type: "vstack",
            spacing: 8,
            alignment: "leading",
            children: [
                {
                    type: "card",
                    title: "Feed Pulse",
                    subtitle: s.feed.title,
                    children: [
                        {
                            type: "picker",
                            id: "select-feed",
                            title: "Source",
                            selectedId: s.feed.id,
                            options: [
                                { id: "hn", title: "Hacker News", systemIcon: "flame.fill" },
                                { id: "swift", title: "Swift.org Blog", systemIcon: "swift" }
                            ]
                        },
                        {
                            type: "textField",
                            id: "filter-feed",
                            value: s.filter,
                            placeholder: "Filter headlines..."
                        },
                        {
                            type: "button",
                            id: "refresh-feed",
                            title: "Refresh Feed",
                            systemIcon: "arrow.clockwise",
                            style: "accent",
                            help: "Fetch latest RSS/Atom headlines"
                        }
                    ]
                },
                {
                    type: "card",
                    title: "Headlines",
                    subtitle: s.lastError ? String(s.lastError) : (filtered.length + " shown"),
                    children: headlineNodes
                }
            ]
        };
    },

    contextMenu: function(subItemId, ctx) {
        return [
            { id: "refresh-feed", title: "Refresh Feed Now", systemImage: "arrow.clockwise" },
            { id: "clear-filter", title: "Clear Filter", systemImage: "line.3.horizontal.decrease.circle" }
        ];
    },

    onAction: function(actionId, ctx, value) {
        if (actionId === "select-feed" && value && FEEDS[value]) {
            purah.storage.set("feedId", value);
            fetchFeed();
            purah.refresh();
        } else if (actionId === "filter-feed") {
            purah.storage.set("filter", String(value || ""));
            purah.refresh();
        } else if (actionId === "clear-filter") {
            purah.storage.set("filter", "");
            purah.refresh();
        } else if (actionId === "refresh-feed") {
            fetchFeed();
        }
    },

    onPollingTick: function(ctx) {
        fetchFeed();
    },

    getAIContext: function(ctx) {
        var s = readState();
        var lines = s.items.slice(0, 5).map(function(it) { return "- " + it.title; });
        return {
            summary: s.feed.title + " (" + s.items.length + " cached headlines).",
            details: lines.join("\n")
        };
    }
};
