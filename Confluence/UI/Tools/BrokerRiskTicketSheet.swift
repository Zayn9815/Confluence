import SwiftUI
import UIKit
import SignalEngine

/// Pure deterministic MT5 Broker Risk Ticket payload & clipboard formatter.
public struct BrokerRiskTicketPayload: Equatable, Sendable {
    public let symbol: String
    public let directionLabel: String
    public let lotSizeValueText: String
    public let unitLabel: String
    public let entryText: String
    public let stopLossText: String
    public let tp1Text: String
    public let tp2Text: String?
    public let riskAmountText: String
    public let reward1AmountText: String
    public let riskRewardLabel: String
    public let isBrokerAdjusted: Bool
    public let fullTicketText: String

    public static func build(
        signal: TradeSignal,
        activeLevels: TradeLevels,
        accountBalance: Double,
        riskPercent: Double,
        accountCurrency: AccountCurrency,
        usdToAccountRate: Double,
        contractSpec: InstrumentContractSpec,
        isBrokerAdjusted: Bool
    ) -> BrokerRiskTicketPayload {
        let dec = PriceFormatHelper.decimals(
            for: signal.symbol,
            marketClass: signal.marketClass,
            referencePrice: activeLevels.entryMid
        )
        let entryStr = PriceFormatHelper.format(activeLevels.entryMid, decimals: dec)
        let slStr = PriceFormatHelper.format(activeLevels.stopLoss, decimals: dec)
        let tp1Str = PriceFormatHelper.format(activeLevels.tp1, decimals: dec)
        let tp2Str: String? = activeLevels.isTP2Enabled
            ? PriceFormatHelper.format(activeLevels.tp2, decimals: dec)
            : nil

        let input = PositionSizeInput(
            symbol: signal.symbol,
            marketClass: signal.marketClass,
            entryPrice: activeLevels.entryMid,
            stopLossPrice: activeLevels.stopLoss,
            tp1Price: activeLevels.tp1,
            accountBalance: accountBalance,
            riskPercent: riskPercent,
            accountCurrency: accountCurrency,
            usdToAccountRate: accountCurrency == .usd ? 1.0 : max(usdToAccountRate, 1e-6),
            quoteToUSDRate: nil,
            contractSpec: contractSpec
        )
        let calc = PositionSizeCalculator.calculate(input)

        let lotText: String = {
            guard let res = calc, res.primaryQuantity.isFinite, res.primaryQuantity > 0 else { return "—" }
            if res.primaryQuantity >= 100 { return String(format: "%.2f", res.primaryQuantity) }
            if res.primaryQuantity >= 1 { return String(format: "%.2f", res.primaryQuantity) }
            return String(format: "%.3f", res.primaryQuantity)
        }()
        let unit = calc?.primaryUnitLabel ?? "lots"
        let ccy = accountCurrency.symbolPrefix
        let riskAmt = calc.map { "\(ccy)\(String(format: "%.2f", $0.riskAmountAccount)) (\(String(format: "%.2f", riskPercent))%)" }
            ?? "\(String(format: "%.2f", riskPercent))% risk"
        let rewardAmt = calc?.estimatedReward1Account.map { "+\(ccy)\(String(format: "%.2f", $0))" } ?? "—"
        let rrLabel = String(format: "1:%.2f", activeLevels.riskRewardRatio)
        let dirLabel = signal.direction.rawValue.uppercased()

        var lines: [String] = [
            "\(signal.symbol) \(dirLabel) (\(signal.timeframe.displayLabel))\(isBrokerAdjusted ? " [Broker-Adjusted]" : "")",
            "Size: \(lotText) \(unit) · Risk \(riskAmt)",
            "Entry: \(entryStr)",
            "SL: \(slStr)",
            "TP1: \(tp1Str) (\(rrLabel))"
        ]
        if let tp2Str {
            lines.append("TP2: \(tp2Str)")
        }

        return BrokerRiskTicketPayload(
            symbol: signal.symbol,
            directionLabel: dirLabel,
            lotSizeValueText: lotText,
            unitLabel: unit,
            entryText: entryStr,
            stopLossText: slStr,
            tp1Text: tp1Str,
            tp2Text: tp2Str,
            riskAmountText: riskAmt,
            reward1AmountText: rewardAmt,
            riskRewardLabel: rrLabel,
            isBrokerAdjusted: isBrokerAdjusted,
            fullTicketText: lines.joined(separator: "\n")
        )
    }
}

/// 1-Tap MT5 Broker Risk Ticket half-sheet for fast manual order entry.
/// Strictly read-only — copies individual fields (Lots, Entry, SL, TP1, TP2) to clipboard in 1 tap.
public struct BrokerRiskTicketSheet: View {
    public let signal: TradeSignal
    public let activeLevels: TradeLevels
    public let isBrokerAdjusted: Bool
    @Bindable public var coordinator: MarketScannerCoordinator
    public let palette: ConfluencePalette
    public let onOpenFullSizer: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var copiedFieldID: String? = nil

    public init(
        signal: TradeSignal,
        activeLevels: TradeLevels,
        isBrokerAdjusted: Bool,
        coordinator: MarketScannerCoordinator,
        palette: ConfluencePalette,
        onOpenFullSizer: @escaping () -> Void
    ) {
        self.signal = signal
        self.activeLevels = activeLevels
        self.isBrokerAdjusted = isBrokerAdjusted
        self.coordinator = coordinator
        self.palette = palette
        self.onOpenFullSizer = onOpenFullSizer
    }

    private var payload: BrokerRiskTicketPayload {
        let p = coordinator.settings.payload
        let spec = coordinator.settings.contractSpec(for: signal.symbol, marketClass: signal.marketClass)
        return BrokerRiskTicketPayload.build(
            signal: signal,
            activeLevels: activeLevels,
            accountBalance: p.defaultAccountBalance,
            riskPercent: p.defaultRiskPercent,
            accountCurrency: p.defaultAccountCurrency,
            usdToAccountRate: p.manualUSDToAccountRate,
            contractSpec: spec,
            isBrokerAdjusted: isBrokerAdjusted
        )
    }

    public var body: some View {
        let ticket = payload
        let dirAccent = palette.color(for: signal.direction)

        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    // Header summary banner
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(ticket.symbol)
                                    .font(.headline.weight(.bold))
                                    .foregroundStyle(palette.primaryInk)
                                Text(ticket.directionLabel)
                                    .font(.caption.weight(.heavy))
                                    .foregroundStyle(dirAccent)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(dirAccent.opacity(0.16), in: Capsule())
                                if ticket.isBrokerAdjusted {
                                    Text("Broker-Adj")
                                        .font(.system(size: 9.5, weight: .bold))
                                        .foregroundStyle(palette.champagneGold)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(palette.champagneGold.opacity(0.15), in: Capsule())
                                }
                            }
                            Text("Risk \(ticket.riskAmountText) · Est. TP1 \(ticket.reward1AmountText) (\(ticket.riskRewardLabel))")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(palette.secondaryInk)
                        }
                        Spacer()
                    }
                    .padding(12)
                    .institutionalCard(palette: palette)

                    // 1-Tap Copy Fields
                    VStack(spacing: 8) {
                        copyRow(id: "lots", title: "VOLUME (\(ticket.unitLabel.uppercased()))", value: ticket.lotSizeValueText, accent: palette.champagneGold)
                        copyRow(id: "entry", title: "ENTRY PRICE", value: ticket.entryText, accent: palette.primaryInk)
                        copyRow(id: "sl", title: "STOP LOSS", value: ticket.stopLossText, accent: palette.shortCrimson)
                        copyRow(id: "tp1", title: "TAKE PROFIT 1", value: ticket.tp1Text, accent: palette.longEmerald)
                        if let tp2 = ticket.tp2Text {
                            copyRow(id: "tp2", title: "TAKE PROFIT 2 (INFO)", value: tp2, accent: palette.longEmerald.opacity(0.85))
                        }
                    }

                    // Primary Actions
                    HStack(spacing: 10) {
                        Button {
                            copyToClipboard(id: "full", text: ticket.fullTicketText)
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: copiedFieldID == "full" ? "checkmark.circle.fill" : "doc.on.doc.fill")
                                Text(copiedFieldID == "full" ? "Copied Ticket" : "Copy Full Ticket")
                                    .font(.subheadline.weight(.bold))
                            }
                            .foregroundStyle(palette.onAccentInk)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 11)
                            .background(palette.champagneGold, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)

                        Button {
                            dismiss()
                            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                                onOpenFullSizer()
                            }
                        } label: {
                            HStack(spacing: 4) {
                                Image(systemName: "slider.horizontal.3")
                                Text("Edit Risk")
                                    .font(.caption.weight(.bold))
                            }
                            .foregroundStyle(palette.primaryInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 11)
                            .background(palette.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .strokeBorder(palette.border, lineWidth: 0.75)
                            )
                        }
                        .buttonStyle(.plain)
                    }

                    Text("Tap any row to copy the exact number for MetaTrader 5. Read-only analysis — verify spread & contract specs with your broker.")
                        .font(.caption2)
                        .foregroundStyle(palette.tertiaryInk)
                }
                .padding(14)
            }
            .background(palette.canvas.ignoresSafeArea())
            .navigationTitle("MT5 Risk Ticket")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
    }

    private func copyRow(id: String, title: String, value: String, accent: Color) -> some View {
        let isCopied = (copiedFieldID == id)
        return Button {
            guard value != "—" else { return }
            copyToClipboard(id: id, text: value)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundStyle(palette.tertiaryInk)
                    Text(value)
                        .font(.title3.weight(.bold).monospacedDigit())
                        .foregroundStyle(accent)
                }
                Spacer()
                HStack(spacing: 4) {
                    Image(systemName: isCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.bold))
                    Text(isCopied ? "Copied" : "Copy")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(isCopied ? palette.onAccentInk : palette.primaryInk)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(isCopied ? palette.longEmerald : palette.elevatedSurface, in: Capsule())
                .overlay(Capsule().strokeBorder(isCopied ? Color.clear : palette.border, lineWidth: 0.75))
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .institutionalCard(palette: palette)
        }
        .buttonStyle(.plain)
    }

    private func copyToClipboard(id: String, text: String) {
        UIPasteboard.general.string = text
        SignalSoundEngine.shared.playCopyConfirmationHaptic(enabled: coordinator.settings.payload.hapticsEnabled)
        copiedFieldID = id
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1.5))
            if copiedFieldID == id {
                copiedFieldID = nil
            }
        }
    }
}
