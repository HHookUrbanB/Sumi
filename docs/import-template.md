# Sumi import template / Sumi 通用导入模板

[English](#english) · [中文](#中文)

## English

Use the template when a platform cannot export a statement: cash, a small
bank, a card that only shows screenshots. Fill one row per transaction in any
spreadsheet app, save as CSV (UTF-8), and import it in Sumi under **导入 →
选择账单文件**. It goes through the same read-only preview, account mapping,
duplicate check and confirmation as platform statements.

Get the empty template from **导入 → 获取通用导入模板（CSV）**, or use
[`sumi-import-template.csv`](sumi-import-template.csv).

| Column (中文 / English) | Required | Format |
|---|---|---|
| 日期 / `date` | yes | `2030-01-31`, `2030-01-31 18:30`, `2030/1/31` |
| 金额 / `amount` | yes | positive, up to 2 decimals; `1,234.50` is fine |
| 币种 / `currency` | no | ISO code such as `CNY`, `HKD`, `USD`; empty means `CNY`. Amounts are never converted. |
| 收支 / `direction` | yes | `支出`/`expense`, `收入`/`income`, `不计收支`/`transfer` |
| 分类 / `category` | no | any text; used for category suggestions and for grouping `不计收支` rows. `收入` with category `退款` is a refund. |
| 账户 / `account` | yes | the account the money left or entered; mapped once to a Sumi account. A name used with several currencies is mapped once per currency (`Wallet · HKD`, `Wallet · USD`), since a Sumi account holds one currency. |
| 对方 / `counterparty` | no | who you paid or who paid you |
| 备注 / `note` | no | free text |
| 交易号 / `transaction_id` | no | a unique ID; when present it is used to skip duplicates |

- Header names may be Chinese or English, in any order; extra columns are ignored.
- Lines starting with `#` are comments.
- `不计收支` rows (moving money between your own accounts) are grouped by
  category, account and the start of the note, and can be recorded as
  transfers or skipped, like platform statements.
- Without a `transaction_id`, two identical rows in one file are kept apart
  and sent to review, so you can confirm they are really two transactions.

Example (synthetic):

```csv
日期,金额,币种,收支,分类,账户,对方,备注,交易号
2030-01-02 08:15,18.00,CNY,支出,餐饮,现金,早餐店,,
2030-01-03,3500.00,CNY,收入,工资,示例银行卡,示例公司,一月工资,PAY-2030-01
2030-01-05 20:00,200.00,CNY,不计收支,还款,示例银行卡,示例信用卡,信用卡还款,
2030-01-06,45.00,HKD,支出,交通,示例交通卡,,,
2030-01-07,18.00,CNY,收入,退款,现金,早餐店,退款,
```

## 中文

平台导不出账单时（现金、小银行、只能截图的卡），用这个模板：在任意表格软件里每行填一笔交易，存成 CSV（UTF-8），再在 Sumi 的**导入 → 选择账单文件**里导入。它和平台账单走同一套流程：只读预览、对应账户、去重、确认后才写入。

空模板可以在**导入 → 获取通用导入模板（CSV）**里获取，也可以用仓库里的 [`sumi-import-template.csv`](sumi-import-template.csv)。

| 列（中文 / English） | 必填 | 格式 |
|---|---|---|
| 日期 / `date` | 是 | `2030-01-31`、`2030-01-31 18:30`、`2030/1/31` |
| 金额 / `amount` | 是 | 正数，最多两位小数，可以写 `1,234.50` |
| 币种 / `currency` | 否 | `CNY`、`HKD`、`USD` 等；留空为 `CNY`。不做任何换算。 |
| 收支 / `direction` | 是 | `支出`、`收入`、`不计收支`（也可写 expense / income / transfer） |
| 分类 / `category` | 否 | 任意文字；用于分类建议和不计收支分组。`收入` 且分类为 `退款` 记为退款。 |
| 账户 / `account` | 是 | 钱从哪个账户出、进哪个账户；导入时对应一次 Sumi 里的账户。同一个账户名用了多种币种时按币种分开对应（如 `钱包 · HKD`、`钱包 · USD`），因为 Sumi 的每个账户只有一种币种。 |
| 对方 / `counterparty` | 否 | 付给谁、谁付给你 |
| 备注 / `note` | 否 | 任意文字 |
| 交易号 / `transaction_id` | 否 | 唯一编号；填了就按它去重 |

- 表头可以用中文或英文，顺序随意，多出来的列会被忽略。
- 以 `#` 开头的行是注释。
- `不计收支`（自己账户之间转钱）按分类、账户和备注开头分组，可以记为转账或不导入，和平台账单一样。
- 没填交易号时，同一文件里完全相同的两行会分开保留并放进待人工处理，由你确认是不是真的两笔。

示例见上方英文部分（合成数据）。
