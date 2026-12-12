import Foundation
import AppKit
import SwiftUI
import Testing
@testable import PurahCore
@testable import PurahUI

@Suite("Vitals column strip")
struct VitalsColumnLayoutTests {
    private func bucket(_ value: Double) -> VitalsBucket {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        return VitalsBucket(start: start, end: start.addingTimeInterval(1), mean: value)
    }

    @Test("Zero buckets produce no bar geometry")
    func zeroBucketsDrawNothing() {
        let bars = VitalsColumnStripLayout.bars(
            buckets: [bucket(0), bucket(0), bucket(0)],
            domain: .percentage,
            size: CGSize(width: 120, height: 40)
        )
        #expect(bars.isEmpty)
    }

    @Test("A non-zero bucket is a bottom-anchored column with a 1.5pt floor")
    func nonZeroBucketDrawsColumn() throws {
        let bars = VitalsColumnStripLayout.bars(
            buckets: [bucket(0.5), bucket(0.000_01)],
            domain: .percentage,
            size: CGSize(width: 100, height: 40)
        )
        #expect(bars.count == 2)
        let half = try #require(bars.first)
        #expect(abs(half.rect.height - 20) < 0.001)
        #expect(abs(half.rect.maxY - 40) < 0.001)
        let floor = try #require(bars.last)
        #expect(floor.rect.height == 1.5)
    }

    @Test("The percentage domain is the rail's fixed 0…1 scale")
    func percentageDomainIsFixed() {
        #expect(VitalsColumnDomain.percentage.height(for: 0) == 0)
        #expect(VitalsColumnDomain.percentage.height(for: 0.01) == 0.01)
        #expect(VitalsColumnDomain.percentage.height(for: 0.54) == 0.54)
        #expect(VitalsColumnDomain.percentage.height(for: 1.4) == 1)
    }

    @Test("The log domain is 1 KB/s to the shared nice-number ceiling")
    func logDomainMatchesThroughputDomain() {
        let lower = 1_024.0
        let ceilingBytes = VitalsThroughputDomain.ceiling(for: 1_048_576)
        let domain = VitalsColumnDomain.log(lower: lower, upper: ceilingBytes)

        #expect(abs(domain.height(for: 5_120) - 0.232_5) < 0.002)
        #expect(abs(domain.height(for: 1_048_576) - 1.0) < 0.0001)
        #expect(domain.height(for: 0) == 0)
    }

    @Test("Slot width comes from the grid, not the samples")
    func barsUseEqualSlotGeometry() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let buckets = (0..<60).map { index in
            let slotStart = start.addingTimeInterval(Double(index) * 0.5)
            return VitalsBucket(
                start: slotStart,
                end: slotStart.addingTimeInterval(0.5),
                mean: index.isMultiple(of: 5) ? 0.5 : 0
            )
        }

        let bars = VitalsColumnStripLayout.bars(
            buckets: buckets,
            domain: .percentage,
            size: CGSize(width: 240, height: 40)
        )

        #expect(bars.count == 12)
        let firstWidth = try #require(bars.first).rect.width
        #expect(bars.allSatisfy { abs($0.rect.width - firstWidth) < 0.0001 })
        for pair in zip(bars, bars.dropFirst()) {
            #expect(abs(pair.1.rect.minX - pair.0.rect.minX - 20.0) < 0.0001)
        }
    }

    @Test("Timed bars sit at their sample fractions")
    func timedBarsFollowPlacements() {
        let bars = VitalsColumnStripLayout.bars(
            buckets: [bucket(0.5), bucket(0.5), bucket(0.5)],
            domain: .percentage,
            size: CGSize(width: 100, height: 10),
            placements: [0, 0.5, 1]
        )

        #expect(bars.count == 3)
        #expect(abs(bars[0].rect.midX - 5) < 0.001)
        #expect(abs(bars[1].rect.midX - 50) < 0.001)
        #expect(abs(bars[2].rect.midX - 95) < 0.001)
    }

    @Test("A missing timed sample leaves a real gap")
    func timedBarsLeaveAGapForAMissingSample() {
        let size = CGSize(width: 100, height: 10)
        let sparse = VitalsColumnStripLayout.bars(
            buckets: [bucket(0.5), bucket(0.5), bucket(0.5), bucket(0.5)],
            domain: .percentage,
            size: size,
            placements: [0, 0.25, 0.75, 1]
        )
        let dense = VitalsColumnStripLayout.bars(
            buckets: [bucket(0.5), bucket(0.5), bucket(0.5), bucket(0.5), bucket(0.5)],
            domain: .percentage,
            size: size,
            placements: [0, 0.25, 0.5, 0.75, 1]
        )

        #expect(abs(dense[2].rect.midX - 50) < 0.001)
        #expect(abs(sparse[2].rect.midX - 75) < 0.001)
        #expect(abs(sparse[2].rect.midX - dense[2].rect.midX - 25) < 0.001)
    }

    @Test("No placements keeps the index-grid geometry")
    func nilPlacementsKeepIndexGrid() {
        let buckets = (0..<6).map { bucket($0.isMultiple(of: 2) ? 0.5 : 0) }
        let size = CGSize(width: 120, height: 20)
        let implicitNil = VitalsColumnStripLayout.bars(
            buckets: buckets,
            domain: .percentage,
            size: size
        )
        let explicitNil = VitalsColumnStripLayout.bars(
            buckets: buckets,
            domain: .percentage,
            size: size,
            placements: nil
        )

        #expect(implicitNil.count == explicitNil.count)
        for (lhs, rhs) in zip(implicitNil, explicitNil) {
            #expect(lhs.index == rhs.index)
            #expect(lhs.rect == rhs.rect)
            #expect(lhs.mean == rhs.mean)
        }
        #expect(implicitNil.first?.rect.minX == 0)
    }

    @Test("Hovered detail keeps the range and follows the scope's time format")
    @MainActor
    func hoveredDetailUsesScopeTimeFormat() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let bucket = VitalsBucket(
            start: start,
            end: start.addingTimeInterval(30),
            mean: 0.5
        )

        for scope in [VitalsTimeScope.realTime30s, .minutes5] {
            let text = VitalsColumnFormatting.hoverDetail(
                for: bucket,
                scope: scope,
                rangeLabel: "30 sec"
            )
            let time = VitalsColumnFormatting.time(start, scope: scope)
            #expect(text == "\(time) · 30 sec")
            #expect(time.split(separator: ":").count == 3)
        }

        for scope in [VitalsTimeScope.hour1, .hours12] {
            let text = VitalsColumnFormatting.hoverDetail(
                for: bucket,
                scope: scope,
                rangeLabel: "1 hr"
            )
            let time = VitalsColumnFormatting.time(start, scope: scope)
            #expect(text == "\(time) · 1 hr")
            #expect(time.split(separator: ":").count == 2)
        }
    }

    @Test("VitalsMetricColumnBand renders with reserved trailing value width and header accessory")
    @MainActor
    func metricColumnBandRendersWithReservedWidth() throws {
        let band = VitalsMetricColumnBand(
            metric: .cpu,
            title: "CPU",
            detail: "Apple M3 · 30 sec",
            rangeLabel: "30 sec",
            liveValue: "7%",
            tint: .green,
            buckets: [bucket(0.07), bucket(0.54), bucket(1.0)],
            domain: .percentage,
            scope: .realTime30s,
            thresholds: VitalsColorThresholds(),
            nowLabel: "now",
            liveFooter: nil,
            rangeFooter: "",
            valueFormatter: { "\(Int(($0 * 100).rounded()))%" },
            plotMinHeight: 20,
            plotMaxHeight: nil,
            extra: nil,
            onCycle: {},
            showsFooter: false,
            headerAccessory: AnyView(Text("1200 RPM").font(.system(size: 7.5, design: .monospaced))),
            valueReservedWidth: 48
        )

        #expect(band.valueReservedWidth == 48)

        let hosting = NSHostingView(rootView: band.frame(width: 320, height: 80))
        hosting.frame = NSRect(x: 0, y: 0, width: 320, height: 80)
        hosting.layoutSubtreeIfNeeded()
        hosting.displayIfNeeded()

        let bitmap = try #require(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: bitmap)
        #expect(bitmap.pixelsWide > 0)
        #expect(bitmap.pixelsHigh > 0)
    }
}
