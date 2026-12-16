// Examples/PurahMarketStarterPlugins/weather-pulse/index.js
// Track 1 JS Starter Plugin: Domain-Allowlisted Live Weather Pulse

var LOCATIONS = {
    sf: { id: "sf", title: "San Francisco", lat: 37.7749, lon: -122.4194 },
    tokyo: { id: "tokyo", title: "Tokyo", lat: 35.6762, lon: 139.6503 },
    london: { id: "london", title: "London", lat: 51.5072, lon: -0.1276 },
    nyc: { id: "nyc", title: "New York", lat: 40.7128, lon: -74.0060 }
};

function readState() {
    var cityId = purah.storage.get("cityId") || "sf";
    var loc = LOCATIONS[cityId] || LOCATIONS.sf;
    var unit = purah.storage.get("unit") || "C";
    var snapshot = purah.storage.get("lastWeather") || {
        tempC: 18,
        windKph: 11,
        summary: "Clear sky · Tap Refresh to fetch live Open-Meteo data.",
        hourly: [15, 16, 18, 20, 19, 17]
    };
    return {
        loc: loc,
        unit: unit === "F" ? "F" : "C",
        snapshot: snapshot
    };
}

function formatTemp(tempC, unit) {
    var val = unit === "F" ? (tempC * 9 / 5 + 32) : tempC;
    return Math.round(val) + "°" + unit;
}

function fetchWeather() {
    var s = readState();
    var url = "https://api.open-meteo.com/v1/forecast?latitude=" + s.loc.lat
        + "&longitude=" + s.loc.lon
        + "&current=temperature_2m,wind_speed_10m&hourly=temperature_2m&forecast_days=1";

    purah.http.fetch(url, {
        method: "GET",
        timeoutMs: 8000,
        onResponse: function(resp, err) {
            if (err || !resp || !resp.ok) {
                purah.storage.set("lastError", err || ("HTTP " + (resp ? resp.status : "error")));
                purah.refresh();
                return;
            }
            try {
                var data = resp.json();
                var current = data.current || {};
                var hourlyArr = (data.hourly && Array.isArray(data.hourly.temperature_2m))
                    ? data.hourly.temperature_2m.slice(0, 6)
                    : [16, 17, 18, 19, 18, 17];
                purah.storage.set("lastWeather", {
                    tempC: typeof current.temperature_2m === "number" ? current.temperature_2m : 18,
                    windKph: typeof current.wind_speed_10m === "number" ? current.wind_speed_10m : 10,
                    summary: "Live Open-Meteo reading for **" + s.loc.title + "**",
                    hourly: hourlyArr
                });
                purah.storage.remove("lastError");
                purah.refresh();
            } catch (parseErr) {
                purah.storage.set("lastError", String(parseErr));
                purah.refresh();
            }
        }
    });
}

module.exports = {
    headerAccessory: function(ctx) {
        var s = readState();
        return {
            text: formatTemp(s.snapshot.tempC, s.unit),
            isSelected: false
        };
    },

    renderDrawer: function(ctx) {
        var s = readState();
        var hourly = Array.isArray(s.snapshot.hourly) && s.snapshot.hourly.length > 0
            ? s.snapshot.hourly
            : [15, 16, 18, 20, 19, 17];
        var minT = Math.min.apply(null, hourly);
        var maxT = Math.max.apply(null, hourly);
        var span = Math.max(1, maxT - minT);
        var bars = [];
        for (var i = 0; i < hourly.length; i++) {
            bars.push({
                id: "h" + i,
                label: "+" + i + "h",
                ratio: Math.min(1, Math.max(0.15, (hourly[i] - minT) / span)),
                isHighlighted: i === 0,
                tone: i === 0 ? "accent" : "neutral"
            });
        }

        var lastError = purah.storage.get("lastError");
        var outlook = lastError
            ? ("**Fetch error:** " + lastError)
            : (s.snapshot.summary + "\n- Wind: `" + Math.round(s.snapshot.windKph) + " km/h`");

        return {
            type: "vstack",
            spacing: 8,
            alignment: "leading",
            children: [
                {
                    type: "card",
                    title: s.loc.title,
                    subtitle: "Open-Meteo HTTPS Allowlist",
                    children: [
                        {
                            type: "hstack",
                            spacing: 8,
                            alignment: "center",
                            children: [
                                { type: "image", systemIcon: "cloud.sun.fill", height: 22, tone: "accent" },
                                { type: "text", text: formatTemp(s.snapshot.tempC, s.unit), style: "metric", tone: "accent" },
                                { type: "spacer", minLength: 4 },
                                { type: "badge", text: Math.round(s.snapshot.windKph) + " km/h", tone: "neutral" }
                            ]
                        },
                        {
                            type: "picker",
                            id: "select-city",
                            title: "City",
                            selectedId: s.loc.id,
                            options: [
                                { id: "sf", title: "San Francisco", systemIcon: "sun.max.fill" },
                                { id: "tokyo", title: "Tokyo", systemIcon: "sparkles" },
                                { id: "london", title: "London", systemIcon: "cloud.rain.fill" },
                                { id: "nyc", title: "New York", systemIcon: "wind" }
                            ]
                        },
                        {
                            type: "markdown",
                            text: outlook
                        }
                    ]
                },
                {
                    type: "barChart",
                    bars: bars,
                    height: 34
                },
                {
                    type: "hstack",
                    spacing: 6,
                    alignment: "center",
                    children: [
                        { type: "button", id: "refresh-weather", title: "Refresh", systemIcon: "arrow.clockwise", style: "accent", help: "Fetch live weather" },
                        { type: "link", title: "Open-Meteo", url: "https://open-meteo.com", systemIcon: "safari" }
                    ]
                }
            ]
        };
    },

    onAction: function(actionId, ctx, value) {
        if (actionId === "select-city" && value && LOCATIONS[value]) {
            purah.storage.set("cityId", value);
            fetchWeather();
            purah.refresh();
        } else if (actionId === "refresh-weather") {
            fetchWeather();
        }
    },

    onPollingTick: function(ctx) {
        fetchWeather();
    },

    settingsSchema: function(ctx) {
        var s = readState();
        return [
            {
                id: "weather-prefs",
                title: "Weather Preferences",
                icon: "cloud.sun.fill",
                items: [
                    {
                        id: "unit",
                        title: "Temperature Unit",
                        type: "segmented",
                        stringValue: s.unit,
                        options: [
                            { id: "C", title: "°C" },
                            { id: "F", title: "°F" }
                        ]
                    }
                ]
            }
        ];
    },

    onSettingChanged: function(key, value, ctx) {
        if (key === "unit") {
            purah.storage.set("unit", value === "F" ? "F" : "C");
            purah.refresh();
        }
    },

    getAIContext: function(ctx) {
        var s = readState();
        return {
            summary: s.loc.title + " weather: " + formatTemp(s.snapshot.tempC, s.unit) + ", wind " + Math.round(s.snapshot.windKph) + " km/h.",
            details: s.snapshot.summary
        };
    }
};
