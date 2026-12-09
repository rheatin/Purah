// Examples/PurahExampleJSPlugin/main.js
// Track 1 (JavaScript Lightweight Plugin) reference example for Project Purah.

var SUB_WATER = "com.example.js.hydration-water";
var SUB_ELECTROLYTES = "com.example.js.hydration-electrolytes";
var SUB_WEEKLY = "com.example.js.hydration-weekly";

var PAST_DAYS = [
    { id: "mon", label: "M", ratio: 0.75 },
    { id: "tue", label: "T", ratio: 1.0 },
    { id: "wed", label: "W", ratio: 0.625 },
    { id: "thu", label: "T", ratio: 0.875 },
    { id: "fri", label: "F", ratio: 0.75 },
    { id: "sat", label: "S", ratio: 0.5 }
];

function clamp(value, minVal, maxVal) {
    return Math.min(maxVal, Math.max(minVal, value));
}

function readNumber(key, fallback) {
    var stored = purah.storage.get(key);
    if (typeof stored === "number" && isFinite(stored)) {
        return stored;
    }
    if (typeof stored === "string") {
        var parsed = Number(stored);
        if (isFinite(parsed)) {
            return parsed;
        }
    }
    return fallback;
}

function readBool(key, fallback) {
    var stored = purah.storage.get(key);
    if (typeof stored === "boolean") {
        return stored;
    }
    if (stored === "true") return true;
    if (stored === "false") return false;
    return fallback;
}

function readState() {
    var cups = Math.max(0, Math.round(readNumber("cups", 0)));
    var electrolytes = Math.max(0, Math.round(readNumber("electrolytes", 0)));
    var goal = clamp(Math.round(readNumber("dailyGoal", 8)), 4, 16);
    var cupSizeMl = clamp(Math.round(readNumber("cupSizeMl", 250)), 100, 500);
    var showToasts = readBool("showToasts", true);
    var ratio = clamp(cups / goal, 0, 1);
    var totalMl = cups * cupSizeMl;
    var remaining = Math.max(0, goal - cups);

    return {
        cups: cups,
        electrolytes: electrolytes,
        goal: goal,
        cupSizeMl: cupSizeMl,
        showToasts: showToasts,
        ratio: ratio,
        totalMl: totalMl,
        remaining: remaining
    };
}

function buildWeeklyBars(todayRatio) {
    var bars = [];
    for (var i = 0; i < PAST_DAYS.length; i++) {
        bars.push({
            id: PAST_DAYS[i].id,
            label: PAST_DAYS[i].label,
            ratio: PAST_DAYS[i].ratio,
            isHighlighted: false
        });
    }
    bars.push({
        id: "sun",
        label: "Now",
        ratio: todayRatio,
        isHighlighted: true
    });
    return bars;
}

function weeklyAverageRatio(todayRatio) {
    var sum = todayRatio;
    for (var i = 0; i < PAST_DAYS.length; i++) {
        sum += PAST_DAYS[i].ratio;
    }
    return clamp(sum / (PAST_DAYS.length + 1), 0, 1);
}

function notifyIfEnabled(state, message) {
    if (state.showToasts) {
        purah.toast(message);
    }
}

function handleAction(actionId) {
    var state = readState();
    if (actionId === "add-cup" || actionId === "quick-cup") {
        var nextCups = state.cups + 1;
        purah.storage.set("cups", nextCups);
        purah.haptic("alignment");
        notifyIfEnabled(state, "Logged cup " + nextCups + " (" + (nextCups * state.cupSizeMl) + " ml)");
        purah.refresh();
        return;
    }
    if (actionId === "undo-cup") {
        var prevCups = Math.max(0, state.cups - 1);
        purah.storage.set("cups", prevCups);
        purah.haptic("alignment");
        notifyIfEnabled(state, "Updated to " + prevCups + " cups");
        purah.refresh();
        return;
    }
    if (actionId === "add-electrolyte") {
        var nextElec = state.electrolytes + 1;
        purah.storage.set("electrolytes", nextElec);
        purah.haptic("alignment");
        notifyIfEnabled(state, "Logged electrolyte packet #" + nextElec);
        purah.refresh();
        return;
    }
    if (actionId === "reset-day") {
        purah.storage.set("cups", 0);
        purah.storage.set("electrolytes", 0);
        purah.haptic("levelChange");
        notifyIfEnabled(state, "Hydration log reset for today");
        purah.refresh();
    }
}

module.exports = {
    railBarState: function(ctx) {
        var s = readState();
        return {
            style: "gauge",
            ratio: s.ratio,
            minimumVisibleFill: 4.0,
            accessibilityValueLabel: s.cups + " of " + s.goal + " cups"
        };
    },

    headerAccessory: function(ctx) {
        var s = readState();
        return {
            text: s.totalMl + " ml",
            isSelected: s.cups >= s.goal
        };
    },

    headerTrailingItems: function(ctx) {
        var s = readState();
        return [
            {
                id: "quick-cup",
                systemIcon: "plus.circle.fill",
                help: "Log one cup (" + s.cupSizeMl + " ml)",
                isActive: false,
                isEmphasized: true,
                isDestructive: false
            }
        ];
    },

    onHeaderAction: function(actionId, ctx) {
        handleAction(actionId);
    },

    renderDrawer: function(ctx) {
        var s = readState();
        var goalReached = s.remaining === 0;
        var rightTitle = goalReached ? "Goal Reached" : (s.remaining + " Cups Left");
        var rightSubtitle = s.totalMl + " / " + (s.goal * s.cupSizeMl) + " ml";
        var footerNote = s.cupSizeMl + " ml per cup | Electrolytes " + s.electrolytes + "/2";

        return {
            type: "vstack",
            spacing: 7,
            alignment: "leading",
            children: [
                {
                    type: "card",
                    children: [
                        {
                            type: "metricRing",
                            value: String(s.cups),
                            unit: "of " + s.goal,
                            subtitle: Math.round(s.ratio * 100) + "% hydrated",
                            progress: s.ratio,
                            rightTitle: rightTitle,
                            rightSubtitle: rightSubtitle,
                            tone: goalReached ? "success" : "accent"
                        }
                    ]
                },
                {
                    type: "barChart",
                    bars: buildWeeklyBars(s.ratio),
                    height: 30
                },
                {
                    type: "buttonRow",
                    items: [
                        {
                            id: "add-cup",
                            title: "+1 Cup",
                            systemIcon: "drop.fill",
                            style: "accent",
                            help: "Log one cup of water"
                        },
                        {
                            id: "undo-cup",
                            title: "Undo",
                            systemIcon: "arrow.uturn.backward",
                            style: "standard",
                            help: "Remove last logged cup"
                        },
                        {
                            id: "reset-day",
                            title: "Reset",
                            systemIcon: "arrow.counterclockwise",
                            style: "ghost",
                            help: "Reset today's count"
                        }
                    ]
                },
                {
                    type: "text",
                    text: footerNote,
                    style: "caption",
                    lineLimit: 1
                }
            ]
        };
    },

    steppedItems: function(ctx) {
        var s = readState();
        var avg = weeklyAverageRatio(s.ratio);
        var avgPct = Math.round(avg * 100);
        return [
            {
                id: SUB_WATER,
                title: "Daily Water",
                subtitle: s.totalMl + " ml",
                systemIcon: "drop.fill",
                badge: s.cups + "/" + s.goal,
                state: s.cups >= s.goal ? "ongoing" : "normal",
                gaugeRatio: s.ratio,
                gaugeStyle: "solid",
                showsRowFill: true
            },
            {
                id: SUB_ELECTROLYTES,
                title: "Electrolytes",
                subtitle: "Mineral balance",
                systemIcon: "bolt.fill",
                badge: s.electrolytes + "/2",
                state: "normal",
                gaugeRatio: clamp(s.electrolytes / 2, 0, 1),
                gaugeStyle: "solid",
                showsRowFill: true
            },
            {
                id: SUB_WEEKLY,
                title: "Weekly Pace",
                subtitle: "7-day average",
                systemIcon: "chart.bar.fill",
                badge: avgPct + "%",
                state: "normal",
                gaugeRatio: avg,
                gaugeStyle: "solid",
                showsRowFill: true
            }
        ];
    },

    renderSteppedRowAccessory: function(subItemId, ctx) {
        var s = readState();
        if (subItemId === SUB_WATER) {
            return {
                type: "button",
                id: "add-cup",
                title: "+1",
                systemIcon: "plus",
                style: "accent",
                help: "Log one cup"
            };
        }
        if (subItemId === SUB_ELECTROLYTES) {
            return {
                type: "button",
                id: "add-electrolyte",
                title: "+1",
                systemIcon: "bolt.fill",
                style: "standard",
                help: "Log electrolyte packet"
            };
        }
        return {
            type: "badge",
            text: Math.round(weeklyAverageRatio(s.ratio) * 100) + "%"
        };
    },

    renderSteppedBody: function(subItemId, ctx) {
        var s = readState();
        if (subItemId === SUB_WATER) {
            return {
                type: "buttonRow",
                items: [
                    { id: "add-cup", title: "+1 Cup", systemIcon: "drop.fill", style: "accent", help: "Log one cup" },
                    { id: "undo-cup", title: "Undo", systemIcon: "arrow.uturn.backward", style: "ghost", help: "Undo last cup" }
                ]
            };
        }
        if (subItemId === SUB_ELECTROLYTES) {
            return {
                type: "buttonRow",
                items: [
                    { id: "add-electrolyte", title: "+1 Packet", systemIcon: "bolt.fill", style: "standard", help: "Log electrolyte packet" },
                    { id: "reset-day", title: "Reset", style: "ghost", help: "Reset day" }
                ]
            };
        }
        return {
            type: "barChart",
            bars: buildWeeklyBars(s.ratio),
            height: 36
        };
    },

    renderOverview: function(ctx) {
        var s = readState();
        var visible = (ctx && Array.isArray(ctx.visibleSubItemIds)) ? ctx.visibleSubItemIds : [];
        var allItems = module.exports.steppedItems(ctx);
        var children = [];

        for (var i = 0; i < allItems.length; i++) {
            var item = allItems[i];
            if (visible.indexOf(item.id) !== -1) {
                continue;
            }
            var rowTone = item.id === SUB_ELECTROLYTES
                ? "success"
                : (item.id === SUB_WEEKLY ? "neutral" : "accent");
            children.push({
                type: "progressRow",
                title: item.title,
                subtitle: item.subtitle,
                trailing: item.badge,
                progress: item.gaugeRatio || 0,
                tone: rowTone,
                actionId: item.id === SUB_ELECTROLYTES ? "add-electrolyte" : "add-cup"
            });
        }

        if (children.length === 0) {
            children.push({
                type: "text",
                text: "All hydration metrics are visible on the rail (" + s.cups + "/" + s.goal + " cups).",
                style: "caption"
            });
        }

        return {
            type: "vstack",
            spacing: 6,
            alignment: "leading",
            children: children
        };
    },

    settingsSchema: function(ctx) {
        var s = readState();
        return [
            {
                id: "hydration-goals",
                title: "Hydration Goals",
                icon: "drop.fill",
                items: [
                    {
                        id: "dailyGoal",
                        title: "Daily Cup Goal",
                        subtitle: "Target cups per day",
                        type: "stepper",
                        doubleValue: s.goal,
                        minValue: 4,
                        maxValue: 16,
                        step: 1,
                        badgeText: s.goal + " cups"
                    },
                    {
                        id: "cupSizeMl",
                        title: "Cup Volume",
                        subtitle: "Milliliters logged per cup",
                        type: "pills",
                        stringValue: String(s.cupSizeMl),
                        options: [
                            { id: "200", title: "200 ml" },
                            { id: "250", title: "250 ml" },
                            { id: "350", title: "350 ml" }
                        ]
                    },
                    {
                        id: "showToasts",
                        title: "Confirmation Toasts",
                        subtitle: "Show a toast when logging cups",
                        type: "toggle",
                        boolValue: s.showToasts
                    }
                ]
            }
        ];
    },

    onSettingChanged: function(key, value, ctx) {
        if (key === "dailyGoal") {
            var goal = clamp(Math.round(Number(value)), 4, 16);
            if (isFinite(goal)) {
                purah.storage.set("dailyGoal", goal);
            }
        } else if (key === "cupSizeMl") {
            var ml = clamp(Math.round(Number(value)), 100, 500);
            if (isFinite(ml)) {
                purah.storage.set("cupSizeMl", ml);
            }
        } else if (key === "showToasts") {
            purah.storage.set("showToasts", value === "true");
        }
        purah.refresh();
    },

    onAction: function(actionId, ctx) {
        handleAction(actionId);
    },

    // Cross-pod handoff: any other pod (Clipboard, Notes, Terminal, Shelf) can
    // send this plugin a line of text, and it counts as one logged cup. The
    // host stamps `sourcePluginId`, so this cannot claim to be someone else.
    handoffTargets: function(ctx) {
        return [
            {
                id: "log_cup",
                title: "Log a Cup",
                systemImage: "drop.fill",
                acceptedKinds: ["text"],
                autoExpandDrawer: true
            }
        ];
    },

    onReceiveHandoff: function(targetId, payload, ctx) {
        if (targetId !== "log_cup" || !payload || payload.kind !== "text") {
            return false;
        }
        var state = readState();
        var cups = 1;
        // "2 cups" is honoured; anything else counts as one.
        var match = /^\s*(\d+)\s*cups?\b/i.exec(payload.text || "");
        if (match) {
            cups = clamp(parseInt(match[1], 10), 1, 16);
        }
        purah.storage.set("cups", state.cups + cups);
        notifyIfEnabled(readState(), "Logged " + cups + " cup(s) from " + (payload.title || "another pod"));
        return true;
    }
};
