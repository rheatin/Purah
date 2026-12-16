// Examples/PurahMarketStarterPlugins/pomodoro-timer/index.js
// Track 1 JS Starter Plugin: Ambient Pomodoro Focus Timer

function readState() {
    var focusMinutes = Number(purah.storage.get("focusMinutes"));
    if (!isFinite(focusMinutes) || focusMinutes < 5 || focusMinutes > 60) focusMinutes = 25;
    var phase = purah.storage.get("phase") || "focus";
    var isRunning = purah.storage.get("isRunning") === true;
    var autoBreak = purah.storage.get("autoBreak");
    if (typeof autoBreak !== "boolean") autoBreak = true;
    var completed = Number(purah.storage.get("completedSessions"));
    if (!isFinite(completed) || completed < 0) completed = 0;

    var totalSec = (phase === "break" ? 5 : focusMinutes) * 60;
    var remaining = Number(purah.storage.get("remainingSeconds"));
    if (!isFinite(remaining) || remaining < 0 || remaining > 3600) remaining = totalSec;

    return {
        focusMinutes: Math.round(focusMinutes),
        phase: phase,
        isRunning: isRunning,
        autoBreak: autoBreak,
        completed: Math.round(completed),
        totalSeconds: totalSec,
        remainingSeconds: Math.round(remaining)
    };
}

function formatMMSS(sec) {
    var s = Math.max(0, Math.round(sec));
    var m = Math.floor(s / 60);
    var r = s % 60;
    return (m < 10 ? "0" + m : String(m)) + ":" + (r < 10 ? "0" + r : String(r));
}

function startTimer() {
    purah.clearAlert();
    purah.storage.set("isRunning", true);
    purah.haptic("alignment");
    purah.refresh();
}

function pauseTimer() {
    purah.storage.set("isRunning", false);
    purah.haptic("alignment");
    purah.refresh();
}

function resetTimer(targetPhase) {
    var s = readState();
    var nextPhase = targetPhase || "focus";
    var nextDuration = (nextPhase === "break" ? 5 : s.focusMinutes) * 60;
    purah.clearAlert();
    purah.storage.set("phase", nextPhase);
    purah.storage.set("isRunning", false);
    purah.storage.set("remainingSeconds", nextDuration);
    purah.haptic("levelChange");
    purah.refresh();
}

module.exports = {
    railBarState: function(ctx) {
        var s = readState();
        var elapsedRatio = s.totalSeconds > 0
            ? Math.min(1, Math.max(0, (s.totalSeconds - s.remainingSeconds) / s.totalSeconds))
            : 0;
        return {
            style: "gauge",
            ratio: s.isRunning ? Math.max(0.08, elapsedRatio) : elapsedRatio,
            minimumVisibleFill: 4.0,
            accessibilityValueLabel: s.phase + " " + formatMMSS(s.remainingSeconds)
        };
    },

    headerAccessory: function(ctx) {
        var s = readState();
        return {
            text: formatMMSS(s.remainingSeconds),
            isSelected: s.isRunning
        };
    },

    renderDrawer: function(ctx) {
        var s = readState();
        var progress = s.totalSeconds > 0
            ? Math.min(1, Math.max(0, (s.totalSeconds - s.remainingSeconds) / s.totalSeconds))
            : 0;
        var phaseTitle = s.phase === "break" ? "Short Break" : "Deep Focus";

        return {
            type: "vstack",
            spacing: 8,
            alignment: "leading",
            children: [
                {
                    type: "card",
                    title: phaseTitle,
                    subtitle: s.completed + " sessions completed today",
                    children: [
                        {
                            type: "metricRing",
                            value: formatMMSS(s.remainingSeconds),
                            unit: s.isRunning ? "LIVE" : "PAUSED",
                            subtitle: s.phase === "break" ? "Recharge" : (s.focusMinutes + "m sprint"),
                            progress: progress,
                            rightTitle: phaseTitle,
                            rightSubtitle: Math.round(progress * 100) + "% elapsed",
                            tone: s.phase === "break" ? "success" : "accent"
                        },
                        {
                            type: "buttonRow",
                            items: [
                                {
                                    id: s.isRunning ? "pause" : "start",
                                    title: s.isRunning ? "Pause" : "Start",
                                    systemIcon: s.isRunning ? "pause.fill" : "play.fill",
                                    style: "accent",
                                    help: s.isRunning ? "Pause focus timer" : "Start focus timer"
                                },
                                {
                                    id: "reset",
                                    title: "Reset",
                                    systemIcon: "arrow.counterclockwise",
                                    style: "ghost",
                                    help: "Reset current session"
                                },
                                {
                                    id: "switch-phase",
                                    title: s.phase === "break" ? "Focus" : "Break",
                                    systemIcon: "forward.end.fill",
                                    style: "standard",
                                    help: "Switch between Focus and Break"
                                }
                            ]
                        }
                    ]
                },
                {
                    type: "card",
                    children: [
                        {
                            type: "slider",
                            id: "focus-duration",
                            title: "Focus Length",
                            value: s.focusMinutes,
                            min: 10,
                            max: 60,
                            step: 5,
                            trailing: s.focusMinutes + "m",
                            tone: "accent"
                        },
                        {
                            type: "toggle",
                            id: "auto-break",
                            title: "Auto-Start Break",
                            subtitle: "Transition into a 5m break when focus ends",
                            isOn: s.autoBreak
                        }
                    ]
                }
            ]
        };
    },

    contextMenu: function(subItemId, ctx) {
        var s = readState();
        return [
            { id: s.isRunning ? "pause" : "start", title: s.isRunning ? "Pause Timer" : "Start Focus", systemImage: s.isRunning ? "pause.fill" : "play.fill" },
            { id: "reset", title: "Reset Session", systemImage: "arrow.counterclockwise", isDestructive: true }
        ];
    },

    onAction: function(actionId, ctx, value) {
        var s = readState();
        if (actionId === "start") {
            startTimer();
        } else if (actionId === "pause") {
            pauseTimer();
        } else if (actionId === "reset") {
            resetTimer("focus");
        } else if (actionId === "switch-phase") {
            resetTimer(s.phase === "break" ? "focus" : "break");
        } else if (actionId === "focus-duration") {
            var mins = Math.round(Number(value));
            if (isFinite(mins) && mins >= 10 && mins <= 60) {
                purah.storage.set("focusMinutes", mins);
                if (!s.isRunning && s.phase === "focus") {
                    purah.storage.set("remainingSeconds", mins * 60);
                }
                purah.refresh();
            }
        } else if (actionId === "auto-break") {
            purah.storage.set("autoBreak", value === "true");
            purah.refresh();
        }
    },

    onPollingTick: function(ctx) {
        var s = readState();
        if (!s.isRunning) return;
        var nextRemaining = s.remainingSeconds - 1;
        if (nextRemaining > 0) {
            purah.storage.set("remainingSeconds", nextRemaining);
            return;
        }
        if (s.phase === "focus") {
            purah.storage.set("completedSessions", s.completed + 1);
            purah.setAlert("Focus session complete (" + s.focusMinutes + "m)", "warning");
            if (s.autoBreak) {
                purah.storage.set("phase", "break");
                purah.storage.set("remainingSeconds", 5 * 60);
                purah.storage.set("isRunning", true);
            } else {
                purah.storage.set("remainingSeconds", 0);
                purah.storage.set("isRunning", false);
            }
        } else {
            purah.setAlert("Break complete — ready for next focus block", "info");
            purah.storage.set("phase", "focus");
            purah.storage.set("remainingSeconds", s.focusMinutes * 60);
            purah.storage.set("isRunning", false);
        }
        purah.refresh();
    },

    getAIContext: function(ctx) {
        var s = readState();
        return {
            summary: "Pomodoro " + s.phase + " (" + (s.isRunning ? "running" : "paused") + ", " + formatMMSS(s.remainingSeconds) + " left, " + s.completed + " done).",
            details: "Focus length: " + s.focusMinutes + "m, autoBreak: " + s.autoBreak
        };
    },

    getAIActions: function(ctx) {
        return [
            { actionId: "start", title: "Start Pomodoro", description: "Start the focus timer" },
            { actionId: "pause", title: "Pause Pomodoro", description: "Pause the active focus timer" },
            { actionId: "reset", title: "Reset Pomodoro", description: "Reset timer to full focus duration" }
        ];
    },

    executeAIAction: function(actionId, params, ctx) {
        if (actionId === "start") {
            startTimer();
            return { succeeded: true, message: "Started Pomodoro timer." };
        }
        if (actionId === "pause") {
            pauseTimer();
            return { succeeded: true, message: "Paused Pomodoro timer." };
        }
        if (actionId === "reset") {
            resetTimer("focus");
            return { succeeded: true, message: "Reset Pomodoro timer." };
        }
        return { succeeded: false, message: "Unknown action: " + actionId };
    }
};
