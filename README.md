<div align="center">

<img src="Sumi/Assets.xcassets/AppIcon.appiconset/Sumi-AppIcon-1024.png" width="128" alt="Sumi app icon: a smiling corn holding a ledger" />

# Sumi

**A quiet, private, local-first personal finance app for iPhone.**

English · [简体中文](README.zh-CN.md)

![Platform](https://img.shields.io/badge/platform-iOS%20%7C%20macOS-7a5cc2?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-SwiftUI%20%2B%20SwiftData-F05138?style=flat-square&logo=swift&logoColor=white)
![Local first](https://img.shields.io/badge/data-local%20only-40ad8f?style=flat-square)
![Status](https://img.shields.io/badge/status-active%20development-f2b84b?style=flat-square)

</div>

<p align="center">
  <img src="docs/images/hero.jpg" alt="Sumi on iPhone: home, statistics and credit card screens" width="100%" />
</p>

Sumi (“小记”) is a personal bookkeeping app built with SwiftUI and SwiftData. It is made for people whose money is spread across bank cards, Alipay, WeChat Pay, credit cards, Buy-Now-Pay-Later and even a Hong Kong Octopus card, and who want **one honest ledger that never leaves their phone**.

No server, no sign-up, no tracking. Your accounts, transactions and categories live in SwiftData on your device; backups are files you export yourself.

> [!NOTE]
> The interface is in **Simplified Chinese**. All screenshots in this README are mockups filled with **made-up demo data**.

## Table of contents

- [Highlights](#highlights)
- [Screenshots](#screenshots)
- [Features](#features)
- [Bill import](#bill-import)
- [Sumi for Mac](#sumi-for-mac)
- [Privacy](#privacy)
- [Getting started](#getting-started)
- [Project structure](#project-structure)
- [Roadmap](#roadmap)
- [Contributing](#contributing)

## Highlights

- 🌽 **Simple to record**: the home screen shows today's spending, a week strip and a big “记一笔” (add) button. Logging takes seconds.
- 💳 **Credit cards done right**: bills are tracked per billing cycle, repayments can be split across cycles, and installment plans show exactly what's left.
- 👥 **AA & reimbursements**: track money friends or your employer owe you, and record partial repayments until a case is settled.
- 🌏 **Multi-currency without lies**: CNY, HKD and other currencies are summed separately. Sumi never adds currencies together without a reliable rate.
- 📚 **Multiple ledgers**: keep daily life, travel or a side project apart, each with its own categories.
- 🤖 **AI insights (Beta)**: totals are computed exactly on device; the AI only explains them.
- 🔒 **Privacy lock**: Face ID / passcode lock, and app-switcher previews are always blurred.

## Screenshots

<p align="center">
  <img src="docs/images/screens-1.png" alt="Home, assets, statistics and credit card billing screens" width="100%" />
</p>
<p align="center">
  <img src="docs/images/screens-2.png" alt="AA and reimbursements, AI insights and privacy lock screens" width="100%" />
</p>

## Features

| | Feature | What it does |
|---|---|---|
| 🏠 | **Home (简单记)** | Today's income and spending per ledger, a swipeable week strip, accounts grouped by type and institution. |
| 💰 | **Assets** | Net worth per currency, assets vs. liabilities, archived accounts, opening balances that don't pollute cash flow. |
| 📊 | **Statistics** | Category breakdown, monthly trend and a 35-day heatmap, filterable by ledger, account and period. |
| 💳 | **Credit card billing** | Per-cycle balances, due dates, repayments allocated to one or more cycles, installment plans with exact per-period preview. |
| 👥 | **AA & reimbursements** | Split bills, advances and reimbursements with “committed” vs. “actually received” amounts and full history. |
| 🚇 | **Octopus card** | Top-ups, deposits and card refunds for Hong Kong's Octopus card, plus shared-wallet balances. |
| 📈 | **Daily yield confirmation** | Money-market fund earnings (e.g. Yu'e Bao) are suggested daily and only count once you confirm them. |
| 🔗 | **Relationships** | Link refunds, reimbursements, fees and discounts to the original transaction; loans and repayments between people. |
| 📚 | **Multiple ledgers** | Separate ledgers, each with its own category set; archive a ledger when you're done with it. |
| 🤖 | **AI insights (Beta)** | Ask questions about your spending. Your OpenAI API key is stored in the Keychain. |
| 💾 | **Backup** | Export / restore a full JSON backup (schema v7) of accounts, categories and transactions. |
| 🔒 | **Privacy lock** | Biometric lock with configurable re-lock delay (immediately, 1, 5 or 15 minutes); optional hiding of amounts in lists. |

## Bill import

Generic importers that anyone can use with the bills they export from their own apps. Everything is parsed on the device.

<p align="center">
  <img src="docs/images/import-pipeline.png" alt="Import pipeline: eight sources, then parse, preview, dedupe and confirm" width="100%" />
</p>

| Source | What to import |
| --- | --- |
| Alipay | Exported bill (CSV) |
| WeChat Pay | Exported bill (CSV / XLSX) or the 交易明细证明 PDF |
| QQ Wallet | Exported bill (CSV) |
| JD | Exported 交易流水 (CSV) |
| HSBC Hong Kong | Monthly bank statement (PDF) |
| Douyin Pay | Transaction statement (PDF) |
| ICBC | 历史明细 for debit and credit cards (PDF) |
| Octopus | Screenshots of the app's transaction list, read with on-device text recognition |
| Anything else | The Sumi CSV template ([format](docs/import-template.md), [empty template](docs/sumi-import-template.csv)), for cash, small banks or apps without an export |

Screenshot import runs Apple's Vision text recognition on the device, with no network. Where screenshots overlap, an identical row (same merchant, amount and minute) seen on more than one screenshot is treated as one transaction, so if you really made two identical charges in the same minute, check the preview. Anything recognised with low confidence goes to review instead of being guessed.

Every import goes through the same flow: **parse → preview → dedupe → confirm**. Rows that look like something already recorded from another source, or like the other side of a transfer between your own accounts, are listed as likely duplicates and left out unless you turn them on. Nothing is written to your ledger until you confirm, and each import batch can be undone as a whole. Account mappings and category rules are configured inside the app and stay on your device.

## Sumi for Mac

<p align="center">
  <img src="docs/images/mac.png" alt="Sumi for Mac: three-column read-only ledger viewer with daily reconciliation" width="100%" />
</p>

[`SumiMac/`](SumiMac/) is a native macOS SwiftUI companion (Swift package, macOS 15+):

- **Read-only ledger viewer**: open a Sumi v7 JSON backup and browse thousands of transactions in a resizable table with search, filters, sorting and per-currency totals.
- **Daily reconciliation**: compare account balances against what your banks show and save reconciliation drafts locally.
- Never modifies the backup file, never syncs with iPhone, no CloudKit. On first launch it shows a synthetic demo ledger.

See [SumiMac/README.md](SumiMac/README.md) for details.

## Privacy

<p align="center">
  <img src="docs/images/privacy.png" alt="What stays on the device and what is sent only when AI insights are used" width="100%" />
</p>

- All data is stored locally with SwiftData. There is no Sumi server or account.
- AI insights are opt-in. Sumi first computes exact totals on device and only sends the minimum statistics needed; it does **not** send individual merchants, notes or account balances.
- This repository contains **no personal financial data**. Real ledgers, bills and backups always stay outside the checkout.

## Getting started

### Requirements

- Xcode with the iOS 27 SDK (the project's deployment target is iOS 27)
- macOS 15+ and Swift 6.1+ for `SumiMac`

### iOS app

```sh
git clone https://github.com/HHookUrbanB/sumi.git
cd sumi
open Sumi.xcodeproj
```

Select the **Sumi** scheme and run on a simulator or your device.

On first launch Sumi creates one ledger (日常账本), five generic accounts (现金, 银行卡, 信用卡, 支付宝, 微信) and a category template. Rename, add or archive accounts as you like. Optional per-account settings live in the account editor: a verified balance (余额基准), “full history verified”, shared wallet, and prepaid-only credit card.

### Mac app

```sh
cd SumiMac
swift build
swift run SumiMac
swift test
```

## Project structure

```text
sumi/
├── Sumi/                 # iOS app (SwiftUI + SwiftData)
│   ├── ContentView.swift     # Tabs: 首页 / 明细 / 资产 / 统计 / 更多
│   ├── Models.swift          # Ledgers, accounts, categories, transactions
│   ├── CreditBilling*.swift  # Credit card cycles & repayments
│   ├── InstallmentPlans.swift
│   ├── SettlementFeature.swift   # AA & reimbursements
│   ├── AIInsightsView.swift
│   ├── PrivacyLock.swift
│   ├── StatementImport*.swift    # Import preview, dedupe and confirm
│   ├── *Parser.swift             # One parser per bill source
│   ├── ScreenshotImport.swift    # On-device OCR for screenshot sources
│   └── SumiBackup.swift      # JSON backup (v7)
├── SumiTests/ SumiUITests/
├── SumiMac/              # macOS companion (Swift package)
├── docs/                 # Import template docs; README images (demo data only)
├── tools/sanitize/       # Local privacy helper used before publishing code
└── FRONTEND_INTERFACE_REQUIREMENTS.md
```

## Roadmap

- [x] Core ledger: accounts, categories, transactions, multiple ledgers
- [x] Credit card billing cycles, repayments and installments
- [x] AA, reimbursements and relationships between transactions
- [x] Octopus card, daily yield confirmation, multi-currency assets
- [x] Privacy lock, JSON backup, AI insights (Beta)
- [x] Sumi for Mac: read-only viewer and daily reconciliation
- [x] Generic bill importers with preview → dedupe → confirm (Alipay, WeChat, QQ Wallet, JD, HSBC, Douyin, CSV template)
- [x] Screenshot import with on-device text recognition (Octopus)
- [x] ICBC import (debit and credit card)
- [ ] In-app configuration for account mappings and category rules
- [ ] Recurring transactions and subscriptions
- [x] Builds cleanly from a fresh clone

## Contributing

Issues and pull requests are welcome. A few ground rules:

1. **Never commit real financial data**: no real card numbers, account names, balances or transactions, including in tests and screenshots. Use synthetic fixtures.
2. Keep features generic: anything specific to one person's accounts belongs in in-app configuration, not in code.
3. Match the existing style: SwiftUI, SwiftData and Chinese UI copy.

## Acknowledgements

Built with ❤️ and 🌽 using SwiftUI, SwiftData and LocalAuthentication.
