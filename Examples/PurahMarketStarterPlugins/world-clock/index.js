// Examples/PurahMarketStarterPlugins/world-clock/index.js
// Track 1 JS Starter Plugin: Multi-timezone World Clock

var CITIES = [
    { id: "utc", name: "UTC", offsetMinutes: 0, icon: "globe" },
    { id: "sf", name: "San Francisco", offsetMinutes: -420, icon: "sun.max.fill" },
    { id: "ny", name: "New York", offsetMinutes: -240, icon: "building.2.fill" },
    { id: "london", name: "London", offsetMinutes: 60, icon: "cloud.fill" },
    { id: "tokyo", name: "Tokyo", offsetMinutes: 540, icon: "sparkles" },
    { id: "shanghai", name: "Shanghai", offsetMinutes: 480, icon: "moon.stars.fill" }
];

function pad2(n) {
    return n < 10 ? ("0" + n) : String(n);
}

function formatClock(nowMs, offsetMinutes, use24h) {
    var shifted = new Date(nowMs + offsetMinutes * 60000);
    var hours = shifted.getUTCHours();
    var mins = shifted.getUTCMinutes();
    if (use24h) {
        return pad2(hours) + ":" + pad2(mins);
    }
    var suffix = hours >= 12 ? "PM" : "AM";
    var h12 = hours % 12;
    if (h12 === 0) h12 = 12;
    return h12 + ":" + pad2(mins) + " " + suffix;
}

function readState() {
    var primaryId = purah.storage.get("primaryCity") || "tokyo";
    var use24h = purah.storage.get("use24h");
    if (typeof use24h !== "boolean") use24h = true;
    var labelNote = purah.storage.get("labelNote") || "";
    var primary = CITIES[0];
    for (var i = 0; i < CITIES.length; i++) {
        if (CITIES[i].id === primaryId) {
            primary = CITIES[i];
            break;
        }
    }
    return {
        primary: primary,
        use24h: use24h,
        labelNote: String(labelNote)
    };
}

module.exports = {
    railBarState: function(ctx) {
        var s = readState();
        var now = Date.now();
        var shifted = new Date(now + s.primary.offsetMinutes * 60000);
        var dayProgress = (shifted.getUTCHours() * 60 + shifted.getUTCMinutes()) / 1440.0;
        return {
            style: "gauge",
            ratio: dayProgress,
            minimumVisibleFill: 4.0,
            accessibilityValueLabel: s.primary.name + " " + formatClock(now, s.primary.offsetMinutes, s.use24h)
        };
    },

    headerAccessory: function(ctx) {
        var s = readState();
        return {
            text: s.primary.name + " " + formatClock(Date.now(), s.primary.offsetMinutes, s.use24h),
            isSelected: false
        };
    },

    renderDrawer: function(ctx) {
        var s = readState();
        var now = Date.now();
        var pickerOptions = [];
        var rows = [];

        for (var i = 0; i < CITIES.length; i++) {
            var city = CITIES[i];
            pickerOptions.push({
                id: city.id,
                title: city.name,
                systemIcon: city.icon
            });
            var timeText = formatClock(now, city.offsetMinutes, s.use24h);
            var isPrimary = city.id === s.primary.id;
            rows.push({
                type: "hstack",
                spacing: 8,
                alignment: "center",
                children: [
                    { type: "image", systemIcon: city.icon, height: 12, tone: isPrimary ? "accent" : "neutral" },
                    { type: "text", text: city.name, style: isPrimary ? "headline" : "body", lineLimit: 1 },
                    { type: "spacer", minLength: 4 },
                    { type: "text", text: timeText, style: "mono", tone: isPrimary ? "accent" : "neutral", lineLimit: 1 }
                ]
            });
        }

        return {
            type: "vstack",
            spacing: 8,
            alignment: "leading",
            children: [
                {
                    type: "card",
                    title: s.primary.name,
                    subtitle: s.labelNote ? s.labelNote : "Pinned Focus Timezone",
                    children: [
                        {
                            type: "hstack",
                            spacing: 8,
                            alignment: "center",
                            children: [
                                { type: "text", text: formatClock(now, s.primary.offsetMinutes, s.use24h), style: "metric", tone: "accent" },
                                { type: "spacer", minLength: 4 },
                                { type: "badge", text: s.use24h ? "24H" : "12H", tone: "neutral" }
                            ]
                        },
                        {
                            type: "picker",
                            id: "select-city",
                            title: "Primary",
                            selectedId: s.primary.id,
                            options: pickerOptions,
                            help: "Choose primary focus timezone"
                        },
                        {
                            type: "toggle",
                            id: "toggle-24h",
                            title: "24-Hour Clock",
                            subtitle: "Display international 24-hour time",
                            isOn: s.use24h,
                            tone: "accent"
                        }
                    ]
                },
                {
                    type: "card",
                    title: "All Zones",
                    children: rows
                }
            ]
        };
    },

    contextMenu: function(subItemId, ctx) {
        return [
            { id: "preset-utc", title: "Pin UTC", systemImage: "globe" },
            { id: "preset-tokyo", title: "Pin Tokyo", systemImage: "sparkles" },
            { id: "preset-sf", title: "Pin San Francisco", systemImage: "sun.max.fill" }
        ];
    },

    onAction: function(actionId, ctx, value) {
        if (actionId === "select-city" && value) {
            purah.storage.set("primaryCity", String(value));
            purah.haptic("alignment");
            purah.refresh();
            return;
        }
        if (actionId === "toggle-24h") {
            var next = value !== undefined ? (value === "true") : !readState().use24h;
            purah.storage.set("use24h", next);
            purah.haptic("alignment");
            purah.refresh();
            return;
        }
        if (actionId === "preset-utc") {
            purah.storage.set("primaryCity", "utc");
            purah.toast("Primary clock set to UTC");
            purah.refresh();
        } else if (actionId === "preset-tokyo") {
            purah.storage.set("primaryCity", "tokyo");
            purah.toast("Primary clock set to Tokyo");
            purah.refresh();
        } else if (actionId === "preset-sf") {
            purah.storage.set("primaryCity", "sf");
            purah.toast("Primary clock set to San Francisco");
            purah.refresh();
        }
    },

    onPollingTick: function(ctx) {
        purah.refresh();
    },

    settingsSchema: function(ctx) {
        var s = readState();
        return [
            {
                id: "world-clock-general",
                title: "World Clock",
                icon: "globe.americas.fill",
                items: [
                    {
                        id: "labelNote",
                        title: "Focus Label",
                        subtitle: "Optional note shown under the primary clock",
                        type: "textField",
                        stringValue: s.labelNote,
                        placeholder: "e.g. Engineering Sync"
                    },
                    {
                        id: "use24h",
                        title: "24-Hour Format",
                        type: "toggle",
                        boolValue: s.use24h
                    }
                ]
            }
        ];
    },

    onSettingChanged: function(key, value, ctx) {
        if (key === "labelNote") {
            purah.storage.set("labelNote", String(value || ""));
        } else if (key === "use24h") {
            purah.storage.set("use24h", value === "true");
        }
        purah.refresh();
    },

    getAIContext: function(ctx) {
        var s = readState();
        var now = Date.now();
        var lines = [];
        for (var i = 0; i < CITIES.length; i++) {
            lines.push(CITIES[i].name + ": " + formatClock(now, CITIES[i].offsetMinutes, s.use24h));
        }
        return {
            summary: "Primary timezone is " + s.primary.name + " (" + formatClock(now, s.primary.offsetMinutes, s.use24h) + ").",
            details: lines.join(" | ")
        };
    }
};
