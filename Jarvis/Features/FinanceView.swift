import SwiftUI

// Finance (read-only): company / private toggle, last update, in, out, anomalies; every number opens its lines.
// Mirrors web/src/app/finance. Numbers come computed from the server (exact decimals); nothing is calculated here.

struct FinanceTotals: Codable, Sendable, Hashable {
    let currency: String
    let `in`: Decimal
    let out: Decimal
    let refunds: Decimal
    let netOut: Decimal
    let excludedTransfers: Decimal
    let excludedCardSettlements: Decimal
    let pendingOut: Decimal
}

struct FinanceAlertItem: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let kind: String
    let account: String
    let occurredOn: String
    let amount: Decimal
    let currency: String
    let title: String
    let explanation: String
    let action: String
}

struct FinanceFreshness: Codable, Sendable, Hashable {
    let stale: Bool
    let neverSynced: Bool
    let completeThrough: Date?
    let staleAccounts: [String]
}

struct FinanceAccountItem: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let label: String
    let displayRef: String
    let kind: String
    let currency: String
    let balance: Decimal?
    let balanceNote: String
    let lastSuccessAt: Date?
    let stale: Bool
}

struct FinanceOverviewData: Codable, Sendable {
    let scope: String
    let from: String
    let to: String
    let totals: [FinanceTotals]
    let alerts: [FinanceAlertItem]
    let freshness: FinanceFreshness
    let accounts: [FinanceAccountItem]
    let answer: String
}

struct FinanceTxnItem: Codable, Sendable, Hashable, Identifiable {
    let id: String
    let account: String
    let date: String
    let amount: Decimal
    let currency: String
    let descriptionUntrusted: String
    let status: String
    let installments: String?
    let venture: String?
    let ventureBasis: String?
}

private struct FinanceLines: Codable, Sendable { let transactions: [FinanceTxnItem] }

enum FinanceMoney {
    static func text(_ d: Decimal, _ ccy: String) -> String {
        d.formatted(.currency(code: ccy).precision(.fractionLength(2)).locale(Locale(identifier: "en_IL")))
    }
}

struct FinanceView: View {
    @State private var scope = "company"
    @State private var company = Resource<FinanceOverviewData>("/api/finance/overview?scope=company")
    @State private var personal = Resource<FinanceOverviewData>("/api/finance/overview?scope=personal")

    private var current: Resource<FinanceOverviewData> { scope == "company" ? company : personal }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                Picker("Account", selection: $scope) {
                    Text("Company").tag("company")
                    Text("Private").tag("personal")
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("finance.scope")

                if let o = current.value {
                    freshness(o.freshness)
                    let t = o.totals.first
                    HStack(spacing: 8) {
                        tile("In", t.map { FinanceMoney.text($0.in, $0.currency) } ?? "—", lines: "from=\(o.from)&to=\(o.to)&bucket=In", title: "Money in")
                        tile("Out", t.map { FinanceMoney.text($0.netOut, $0.currency) } ?? "—", lines: "from=\(o.from)&to=\(o.to)&bucket=Out", title: "Money out")
                        Card {
                            Text("Anomalies").font(.caption).foregroundStyle(.secondary)
                            Text("\(o.alerts.count)").font(.headline).foregroundStyle(o.alerts.isEmpty ? Color.primary : Color.orange)
                        }
                    }
                    if let t, t.excludedTransfers > 0 || t.excludedCardSettlements > 0 {
                        Text("Not counted (avoids double counting): transfers \(FinanceMoney.text(t.excludedTransfers, t.currency)), itemized card debit \(FinanceMoney.text(t.excludedCardSettlements, t.currency))")
                            .font(.caption).foregroundStyle(.secondary)
                    }

                    SectionHeader(title: "Anomalies", count: o.alerts.count)
                    if o.alerts.isEmpty { Card { Text("Nothing unusual in this period.").foregroundStyle(.secondary) } }
                    ForEach(o.alerts) { a in
                        NavigationLink {
                            FinanceLinesView(title: a.title, query: "scope=\(scope)&from=\(o.from)&to=\(o.to)&alertId=\(a.id)")
                        } label: {
                            Card(tint: .orange) {
                                HStack { Text(a.title).font(.headline); Spacer(); Text(FinanceMoney.text(a.amount, a.currency)).font(.headline.monospacedDigit()) }
                                Text(a.explanation).font(.subheadline)
                                Text(a.action).font(.caption).foregroundStyle(.secondary)
                                Text("\(a.occurredOn) · \(a.account)").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                    }

                    SectionHeader(title: "What Jarvis would say")
                    Card { Text(o.answer).font(.subheadline) }

                    SectionHeader(title: "Accounts", count: o.accounts.count)
                    ForEach(o.accounts) { a in
                        Card {
                            HStack {
                                Text("\(a.label) \(a.displayRef)").font(.subheadline)
                                Spacer()
                                if let b = a.balance { Text(FinanceMoney.text(b, a.currency)).font(.subheadline.weight(.semibold).monospacedDigit()) }
                                else { Text("no balance").font(.caption).foregroundStyle(.secondary) }
                            }
                            Text(a.lastSuccessAt.map { "last sync \($0.formatted(.relative(presentation: .named)))" } ?? "never synced")
                                .font(.caption).foregroundStyle(a.stale ? Color.orange : Color.secondary)
                        }
                    }
                } else if let e = current.error {
                    Card { Text(e).foregroundStyle(.secondary) }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 16).padding(.bottom, 30)
        }
        .navigationTitle("Finance")
        .live(every: 120) {
            async let a: Void = company.load(); async let b: Void = personal.load()
            _ = await (a, b)
        }
    }

    @ViewBuilder private func freshness(_ f: FinanceFreshness) -> some View {
        if f.neverSynced {
            Label("Never synced yet", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
        } else if f.stale {
            Label("Stale: complete only up to \(f.completeThrough?.formatted(date: .abbreviated, time: .shortened) ?? "—")", systemImage: "exclamationmark.triangle")
                .font(.caption).foregroundStyle(.orange)
        } else if let c = f.completeThrough {
            Text("Updated \(c.formatted(.relative(presentation: .named)))").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func tile(_ label: String, _ value: String, lines: String, title: String) -> some View {
        NavigationLink {
            FinanceLinesView(title: title, query: "scope=\(scope)&\(lines)&limit=200")
        } label: {
            Card {
                Text(label).font(.caption).foregroundStyle(.secondary)
                Text(value).font(.headline.monospacedDigit()).lineLimit(1).minimumScaleFactor(0.6)
            }
        }
        .buttonStyle(.plain)
    }
}

struct FinanceLinesView: View {
    let title: String
    @State private var lines: Resource<FinanceLines>

    init(title: String, query: String) {
        self.title = title
        _lines = State(initialValue: Resource<FinanceLines>("/api/finance/transactions?\(query)"))
    }

    var body: some View {
        List(lines.value?.transactions ?? []) { t in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(t.descriptionUntrusted).font(.subheadline).lineLimit(1)
                    Spacer()
                    Text(FinanceMoney.text(t.amount, t.currency)).font(.subheadline.weight(.semibold).monospacedDigit())
                }
                Text([t.date, t.account, t.status == "Pending" ? "pending" : nil, t.installments.map { "installment \($0)" },
                      t.ventureBasis != nil ? t.venture.map { "venture: \($0)" } : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle(title)
        .task { await lines.load() }
    }
}
