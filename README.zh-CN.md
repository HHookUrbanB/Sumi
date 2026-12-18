<div align="center">

<img src="Sumi/Assets.xcassets/AppIcon.appiconset/Sumi-AppIcon-1024.png" width="128" alt="Sumi 图标：抱着账本的小玉米" />

# Sumi

**一个安静、私密、本地优先的 iPhone 记账 App。**

[English](README.md) · 简体中文

![Platform](https://img.shields.io/badge/platform-iOS%20%7C%20macOS-7a5cc2?style=flat-square)
![Swift](https://img.shields.io/badge/Swift-SwiftUI%20%2B%20SwiftData-F05138?style=flat-square&logo=swift&logoColor=white)
![Local first](https://img.shields.io/badge/数据-只在本机-40ad8f?style=flat-square)
![Status](https://img.shields.io/badge/状态-积极开发中-f2b84b?style=flat-square)

</div>

<p align="center">
  <img src="docs/images/hero.jpg" alt="Sumi iPhone 界面：首页、统计、信用卡账期" width="100%" />
</p>

Sumi（小记）是一个用 SwiftUI + SwiftData 写的个人记账 App。如果你的钱分散在银行卡、支付宝、微信、信用卡、花呗，甚至香港的八达通里，又想要**一本诚实、只留在自己手机上的账本**，Sumi 就是为你做的。

没有服务器，不用注册，没有追踪。账户、流水和分类都存在本机的 SwiftData 里；备份文件由你自己导出。

> [!NOTE]
> 本页所有截图都是示意图，里面的账户、金额全部是**虚构的演示数据**。

## 目录

- [亮点](#亮点)
- [截图](#截图)
- [功能一览](#功能一览)
- [账单导入](#账单导入)
- [Mac 版](#mac-版)
- [隐私](#隐私)
- [快速开始](#快速开始)
- [项目结构](#项目结构)
- [路线图](#路线图)
- [参与贡献](#参与贡献)

## 亮点

- 🌽 **记账够简单**：首页就是今天的收支、一周日期条和大大的「记一笔」，几秒记完。
- 💳 **信用卡算得清**：按账期记账，一笔还款可以分到多个账期，分期还剩多少一目了然。
- 👥 **AA 与报销**：朋友欠的、公司要报的，记下应收和实际到账，收齐为止。
- 🌏 **多币种不乱加**：人民币、港币等按原币分别汇总，没有可靠汇率时绝不跨币种相加。
- 📚 **多账本**：日常、旅行、副业分开记，每个账本有自己的分类。
- 🤖 **AI 账单分析（Beta）**：金额先在本机精确算好，AI 只负责解释。
- 🔒 **隐私锁**：Face ID / 密码解锁，切到后台时预览始终模糊。

## 截图

<p align="center">
  <img src="docs/images/screens-1.png" alt="首页、资产、统计、信用卡账期" width="100%" />
</p>
<p align="center">
  <img src="docs/images/screens-2.png" alt="AA 与报销、AI 账单分析、隐私锁" width="100%" />
</p>

## 功能一览

| | 功能 | 说明 |
|---|---|---|
| 🏠 | **首页（简单记）** | 按账本显示今日收支、可左右切换的周条，账户按类型和机构分组。 |
| 💰 | **资产** | 按币种汇总净资产，区分资产与负债，支持归档账户；历史期初不计入收支和现金流。 |
| 📊 | **统计** | 分类支出、月度趋势、最近 35 天热力图，可按账本、账户、时间筛选。 |
| 💳 | **信用卡账期** | 每期待还、还款日，还款可分配到一个或多个账期；分期方案带逐期精确分摊预览。 |
| 👥 | **AA 与报销** | AA、垫付、报销，区分「应收」与「已收」，保留完整到账记录。 |
| 🚇 | **八达通** | 充值、按金、退卡，以及共同钱包余额。 |
| 📈 | **每日收益确认** | 余额宝等理财每日收益先作为预计值，确认后才计入余额。 |
| 🔗 | **借还与关联** | 退款、报销、手续费、优惠可关联到原交易；记录和朋友之间的借还。 |
| 📚 | **多账本** | 账本彼此独立，分类按账本分别管理，用完可以归档。 |
| 🤖 | **AI 账单分析（Beta）** | 用自然语言问自己的账；OpenAI API 密钥只保存在本机钥匙串。 |
| 💾 | **备份** | 导出 / 恢复完整 JSON 备份（v7），包含账户、分类和全部流水。 |
| 🔒 | **隐私锁** | 生物识别解锁，可设重新验证时间（立即 / 1 / 5 / 15 分钟）；可隐藏列表中的金额。 |

## 账单导入

通用的导入器：任何人都能用自己从 App 里导出的账单。所有解析都在手机上完成。

<p align="center">
  <img src="docs/images/import-pipeline.png" alt="导入流程：8 个来源，解析、预览、去重、确认入账" width="100%" />
</p>

| 来源 | 导入什么 |
| --- | --- |
| 支付宝 | 导出的账单（CSV） |
| 微信支付 | 导出的账单（CSV / XLSX），或「交易明细证明」PDF |
| QQ 钱包 | 导出的账单（CSV） |
| 京东 | 导出的交易流水（CSV） |
| 汇丰（香港） | 银行月结单（PDF） |
| 抖音支付 | 交易明细（PDF） |
| 工商银行 | 借记卡、信用卡的历史明细（PDF） |
| 八达通 | App 交易记录的截图，在手机上识别文字 |
| 其他任何来源 | Sumi 通用 CSV 模板（[格式说明](docs/import-template.md)、[空模板](docs/sumi-import-template.csv)），适合现金、小银行或导不出账单的 App |

截图导入用系统自带的 Vision 在手机上识别文字，不联网。连续滚动的截图有重叠时，不同截图里商户、金额、时间（到分钟）完全相同的记录会当成同一笔；如果你真的在同一分钟有两笔一模一样的消费，请在预览里核对。认得没把握的记录会放进待人工处理，不会自动猜。

每次导入都走同一套流程：**解析 → 预览 → 去重 → 确认入账**。看起来和其他来源已有记录重复的、或是自己账户互转另一边的，会列为可能重复，默认不导入，你打开开关才会导入。你确认之前不会写入账本，每批导入都可以整批撤销。账户映射和分类规则在 App 里配置，只保存在本机。

## Mac 版

<p align="center">
  <img src="docs/images/mac.png" alt="Sumi for Mac：三栏只读账本查看与每日核账" width="100%" />
</p>

[`SumiMac/`](SumiMac/) 是原生 macOS SwiftUI 配套应用（Swift package，macOS 15+）：

- **只读账本查看**：打开 Sumi v7 JSON 备份，在可调列宽的表格里搜索、筛选、排序上万笔流水，按币种分别统计。
- **每日核账**：把账户余额和银行 App 里看到的对一遍，核账草稿保存在本机。
- 不修改备份文件，不与 iPhone 同步，不启用 CloudKit。首次启动会显示一份合成演示账本。

详见 [SumiMac/README.md](SumiMac/README.md)。

## 隐私

<p align="center">
  <img src="docs/images/privacy.png" alt="留在设备上的数据，以及只在使用 AI 时发送的内容" width="100%" />
</p>

- 所有数据用 SwiftData 存在本机。Sumi 没有服务器，也没有账号体系。
- AI 分析需要你主动开启。Sumi 先在本机精确汇总，只把最少必要的统计数据交给 AI，**不会**发送逐笔商家、备注或账户余额。
- 本仓库**不包含任何个人财务数据**。真实账本、账单和备份始终放在仓库目录之外。

## 快速开始

### 环境要求

- 带 iOS 27 SDK 的 Xcode（工程部署目标为 iOS 27）
- `SumiMac` 需要 macOS 15+ 和 Swift 6.1+

### iOS App

```sh
git clone https://github.com/HHookUrbanB/sumi.git
cd sumi
open Sumi.xcodeproj
```

选择 **Sumi** scheme，在模拟器或真机上运行。

首次启动会创建一个账本（日常账本）、五个通用账户（现金、银行卡、信用卡、支付宝、微信）和一套分类模板，可自行改名、新增或归档。账户编辑页里还有可选设置：余额基准、完整历史已核对、共同钱包、预存型信用卡。

### Mac App

```sh
cd SumiMac
swift build
swift run SumiMac
swift test
```

## 项目结构

```text
sumi/
├── Sumi/                 # iOS App（SwiftUI + SwiftData）
│   ├── ContentView.swift     # 底部标签：首页 / 明细 / 资产 / 统计 / 更多
│   ├── Models.swift          # 账本、账户、分类、流水
│   ├── CreditBilling*.swift  # 信用卡账期与还款
│   ├── InstallmentPlans.swift    # 分期
│   ├── SettlementFeature.swift   # AA 与报销
│   ├── AIInsightsView.swift      # AI 账单分析
│   ├── PrivacyLock.swift         # 隐私锁
│   ├── StatementImport*.swift    # 导入预览、去重与确认
│   ├── *Parser.swift             # 每个账单来源一个解析器
│   ├── ScreenshotImport.swift    # 截图来源的本机文字识别
│   └── SumiBackup.swift      # JSON 备份（v7）
├── SumiTests/ SumiUITests/
├── SumiMac/              # macOS 配套应用（Swift package）
├── docs/                 # 导入模板说明；README 图片（仅演示数据）
├── tools/sanitize/       # 发布代码前使用的本地隐私检查工具
└── FRONTEND_INTERFACE_REQUIREMENTS.md
```

## 路线图

- [x] 基础记账：账户、分类、流水、多账本
- [x] 信用卡账期、还款与分期
- [x] AA、报销与交易关联
- [x] 八达通、每日收益确认、多币种资产
- [x] 隐私锁、JSON 备份、AI 账单分析（Beta）
- [x] Mac 版：只读查看与每日核账
- [x] 通用账单导入：预览 → 去重 → 确认（支付宝、微信、QQ 钱包、京东、汇丰、抖音、通用模板）
- [x] 截图导入，在手机上识别文字（八达通）
- [x] 工商银行导入（借记卡、信用卡）
- [ ] 在 App 内配置账户映射和分类规则
- [ ] 周期记账与订阅
- [x] 全新克隆即可直接编译

## 参与贡献

欢迎提 Issue 和 Pull Request。几条基本约定：

1. **绝不提交真实财务数据**：卡号、户名、余额、流水都不行，测试和截图也一样。请使用合成数据。
2. 功能保持通用：只和某个人账户有关的东西应该放进 App 内配置，而不是写进代码。
3. 沿用现有风格：SwiftUI、SwiftData、中文界面文案。

## 致谢

用 ❤️ 和 🌽，以及 SwiftUI、SwiftData、LocalAuthentication 制作。
