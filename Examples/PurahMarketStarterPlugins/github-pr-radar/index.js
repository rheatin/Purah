// Examples/PurahMarketStarterPlugins/github-pr-radar/index.js
// Track 1 JS Starter Plugin: GitHub PR Radar (SecretStore PAT + HTTPS Allowlist)

function readState() {
    var repo = purah.storage.get("repo") || "rheatin/Purah";
    var filterQuery = purah.storage.get("filterQuery") || "";
    var prs = purah.storage.get("cachedPRs");
    if (!Array.isArray(prs)) {
        prs = [
            {
                number: 101,
                title: "Add Track 1 JS Runtime & Declarative UI",
                author: "maintainer",
                draft: false,
                url: "https://github.com/rheatin/Purah"
            }
        ];
    }
    return {
        repo: String(repo),
        filterQuery: String(filterQuery),
        hasToken: purah.secrets.has("githubToken"),
        prs: prs,
        lastError: purah.storage.get("lastError")
    };
}

function fetchPullRequests() {
    var s = readState();
    var parts = s.repo.split("/");
    if (parts.length !== 2 || !parts[0] || !parts[1]) {
        purah.storage.set("lastError", "Set repository as owner/name in Settings.");
        purah.refresh();
        return;
    }

    var headers = {
        "Accept": "application/vnd.github+json",
        "X-GitHub-Api-Version": "2022-11-28"
    };
    var token = purah.secrets.get("githubToken");
    if (token) {
        headers["Authorization"] = "Bearer " + token;
    }

    var url = "https://api.github.com/repos/" + encodeURIComponent(parts[0]) + "/" + encodeURIComponent(parts[1]) + "/pulls?state=open&per_page=8";
    purah.http.fetch(url, {
        method: "GET",
        headers: headers,
        timeoutMs: 9000,
        onResponse: function(resp, err) {
            if (err || !resp || !resp.ok) {
                purah.storage.set("lastError", err || ("GitHub HTTP " + (resp ? resp.status : "error")));
                purah.refresh();
                return;
            }
            try {
                var list = resp.json();
                var mapped = [];
                if (Array.isArray(list)) {
                    for (var i = 0; i < Math.min(list.length, 8); i++) {
                        var pr = list[i];
                        mapped.push({
                            number: pr.number || 0,
                            title: String(pr.title || "Untitled PR"),
                            author: (pr.user && pr.user.login) ? String(pr.user.login) : "unknown",
                            draft: Boolean(pr.draft),
                            url: String(pr.html_url || ("https://github.com/" + s.repo))
                        });
                    }
                }
                purah.storage.set("cachedPRs", mapped);
                purah.storage.remove("lastError");
                var readyCount = mapped.filter(function(item) { return !item.draft; }).length;
                if (readyCount > 0) {
                    purah.setAlert(readyCount + " open PR(s) in " + s.repo, "info");
                } else {
                    purah.clearAlert();
                }
                purah.refresh();
            } catch (e) {
                purah.storage.set("lastError", String(e));
                purah.refresh();
            }
        }
    });
}

module.exports = {
    railBarState: function(ctx) {
        var s = readState();
        return {
            style: "gauge",
            ratio: Math.min(1, s.prs.length / 8),
            minimumVisibleFill: 4.0,
            accessibilityValueLabel: s.prs.length + " open pull requests"
        };
    },

    headerAccessory: function(ctx) {
        var s = readState();
        return {
            text: s.prs.length + " PRs",
            isSelected: s.prs.length > 0
        };
    },

    renderDrawer: function(ctx) {
        var s = readState();
        var query = s.filterQuery.toLowerCase();
        var visible = s.prs.filter(function(pr) {
            if (!query) return true;
            return pr.title.toLowerCase().indexOf(query) !== -1
                || pr.author.toLowerCase().indexOf(query) !== -1
                || String(pr.number).indexOf(query) !== -1;
        });

        var prChildren = [];
        for (var i = 0; i < visible.length; i++) {
            var pr = visible[i];
            prChildren.push({
                type: "vstack",
                spacing: 2,
                alignment: "leading",
                children: [
                    {
                        type: "hstack",
                        spacing: 6,
                        alignment: "center",
                        children: [
                            { type: "badge", text: "#" + pr.number, tone: pr.draft ? "neutral" : "accent" },
                            { type: "link", title: pr.title, url: pr.url, tone: pr.draft ? "neutral" : "accent" }
                        ]
                    },
                    {
                        type: "text",
                        text: "@" + pr.author + (pr.draft ? " · Draft" : " · Ready for review"),
                        style: "caption",
                        lineLimit: 1
                    }
                ]
            });
            if (i + 1 < visible.length) {
                prChildren.push({ type: "divider" });
            }
        }

        if (prChildren.length === 0) {
            prChildren.push({
                type: "text",
                text: "No matching open pull requests.",
                style: "caption"
            });
        }

        var statusLine = s.lastError
            ? ("**Sync notice:** " + s.lastError)
            : ("Repo: `" + s.repo + "` · Auth: **" + (s.hasToken ? "SecretStore PAT" : "Public") + "**");

        return {
            type: "vstack",
            spacing: 8,
            alignment: "leading",
            children: [
                {
                    type: "card",
                    title: "GitHub PR Radar",
                    subtitle: s.repo,
                    children: [
                        { type: "markdown", text: statusLine },
                        {
                            type: "textField",
                            id: "filter-prs",
                            value: s.filterQuery,
                            placeholder: "Filter PRs by title, #id, or author..."
                        },
                        {
                            type: "buttonRow",
                            items: [
                                { id: "refresh-prs", title: "Sync", systemIcon: "arrow.clockwise", style: "accent", help: "Fetch open pull requests" },
                                { id: "open-settings", title: "Token", systemIcon: "key.fill", style: "ghost", help: "Configure GitHub PAT in SecretStore" }
                            ]
                        }
                    ]
                },
                {
                    type: "card",
                    title: "Open Pull Requests",
                    children: prChildren
                }
            ]
        };
    },

    contextMenu: function(subItemId, ctx) {
        return [
            { id: "refresh-prs", title: "Sync Pull Requests", systemImage: "arrow.clockwise" },
            { id: "open-repo", title: "Open Repo on GitHub", systemImage: "safari" },
            { id: "clear-alert", title: "Dismiss PR Alert", systemImage: "bell.slash" }
        ];
    },

    onAction: function(actionId, ctx, value) {
        var s = readState();
        if (actionId === "filter-prs") {
            purah.storage.set("filterQuery", String(value || ""));
            purah.refresh();
        } else if (actionId === "refresh-prs") {
            fetchPullRequests();
        } else if (actionId === "open-settings") {
            purah.openSettings();
        } else if (actionId === "open-repo") {
            purah.openURL("https://github.com/" + s.repo + "/pulls");
        } else if (actionId === "clear-alert") {
            purah.clearAlert();
        }
    },

    onPollingTick: function(ctx) {
        fetchPullRequests();
    },

    settingsSchema: function(ctx) {
        var s = readState();
        return [
            {
                id: "github-connection",
                title: "GitHub Connection",
                icon: "arrow.triangle.pull",
                items: [
                    {
                        id: "repo",
                        title: "Repository",
                        subtitle: "owner/repo format",
                        type: "textField",
                        stringValue: s.repo,
                        placeholder: "owner/repo"
                    },
                    {
                        id: "githubToken",
                        title: "Personal Access Token",
                        subtitle: "Stored strictly in Purah SecretStore (never UserDefaults)",
                        type: "secretField",
                        boolValue: s.hasToken,
                        placeholder: "ghp_..."
                    }
                ]
            }
        ];
    },

    onSettingChanged: function(key, value, ctx) {
        if (key === "repo") {
            purah.storage.set("repo", String(value || "").trim());
            purah.refresh();
        }
    },

    onSecretChanged: function(key, isConfigured, ctx) {
        if (key === "githubToken") {
            purah.toast(isConfigured ? "GitHub PAT saved to SecretStore" : "GitHub PAT cleared");
            purah.refresh();
        }
    },

    getAIContext: function(ctx) {
        var s = readState();
        var titles = s.prs.slice(0, 5).map(function(pr) {
            return "#" + pr.number + " " + pr.title + " (@" + pr.author + ")";
        });
        return {
            summary: s.repo + " has " + s.prs.length + " open pull request(s).",
            details: titles.join("\n")
        };
    }
};
