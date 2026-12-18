# Sumi Mac AI Lab 0.6

Synthetic-ledger prototype, isolated from 0.4 and other ledgers. It has no backup import, phone sync, network API, or live posting. Uses a separate bundle ID and local demo-draft directory.

## Try the exact flows

Open Sumi AI Lab 0.6. Start from today in 逐日核账, click one of the mock rows, then click 查看分类建议.

- 129 CNY income from 演示书店: shows the proposed change 收入 → 退款 and a prior payment candidate. 填入草稿（不保存） only prefills; it takes a separate save to create a local demo draft.
- 89 CNY income from 演示文具店: two plausible originals, no applicable draft.
- 67 CNY income from 演示花店: one purchase but an additional refund candidate, so no applicable draft.
- 500 CNY income from 演示电子钱包: suspected transfer with no reverse candidate. Even a same-amount candidate would not be accepted as proof.
- 36 CNY expense from 演示咖啡馆: transaction type is unchanged.

The proposal conveys only a type change and does not independently change accounting classification, balance or amount. Evidence is sorted with deterministic UUID tiebreaking and deduplicated by row UUID. The first five rows are shown with the total. If the draft editor has unsaved fields, the advice is still readable, but prefilling is disabled until the fields are saved or cleared.

Icons use system SF Symbols with visible text; no external icon assets. Visual audit prioritizes showing the exact transaction first, separating candidate rows from the transaction, labeling unchanged fields and ambiguity, and making the uncommitted nature of the action explicit.

Build/tests: `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swift test --disable-sandbox`. The earlier terminal check found Apple on-device classification unavailable on this Mac. Rule-only mode is visible when model invocation is unavailable; this does not mean on-device inference has been verified.

## Demo review queue (0.6)

In 逐日核账, open 演示核账队列. Four mock cases: book, stationery, flowers and wallet.
保留原分类 and 跳过，不作判断 store different decisions. Close and reopen to resume
at the next case. Decisions are written only after a button press, in a separate
synthetic-review-progress.json file. Opening the queue creates nothing. The queue
does not change categories, write a draft, post a transaction, or modify previous
versions. A damaged or externally changed progress file is not overwritten by a
stale view. The app also has a separate 0.6 draft directory.
