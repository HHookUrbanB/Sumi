# Sumi Mac Preview

原生 macOS SwiftUI 只读首版。首次启动使用确定性的合成测试账本，也可由用户主动选择现有 Sumi v7 JSON 备份进行只读查看。

- 独立标识：`com.henry.SumiMacPreview`
- 不读取 Sumi iOS 容器或原始账单；只有用户点击“打开 Sumi 备份”并选择文件时才读取
- 不启用 CloudKit，也不与 iPhone 同步
- 12,000 笔测试流水用于表格、筛选、排序、详情和分币种统计验证
- 备份以映射只读方式解析到内存，不建立或覆盖任何 SwiftData store，不修改所选文件
- 仅支持当前明确核验的 v7 schema；损坏、未来版本、重复流水、悬空账户或账本引用会被拒绝

运行 `Sumi-Mac-Preview.app` 即可。界面顶部持续显示数据边界。

## 已实现

- 原生三栏桌面布局和可调整列宽流水表格
- 关键词、类型、币种、日期、金额、账户、分类组合筛选及重置
- 日期、金额、账户、分类、对方排序和只读详情
- 各币种独立的流入、支出、净额与分类图表，不跨币种相加
- 用户选择 Sumi v7 JSON 备份后的内存只读查看

## 明确未实现或未验证

- 不提供编辑、批量修改、数据迁移、CloudKit 或手机同步
- 不直接打开 SwiftData `.store`；历史账本须先由 Sumi 正常导出为 v7 JSON
- 因 Computer Use 权限通道反复弹窗并最终超时，本次未完成自动化桌面交互和截图验证；未将此项虚报为通过
- iOS 工程源码没有被此原型修改，因此未为本轮重复构建 iOS target

## 真实数据

真实账本快照、备份和核账草稿不在仓库里，统一放在本机 `~/Henry's Knowledge Base/Ledger/Sumi/`。在 App 里点「打开 Sumi 备份」选择其中的 v7 JSON 即可；核账草稿保存在本机 `~/Library/Application Support/SumiMacPreview/`。

开发验证：

```sh
env DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer \
  CLANG_MODULE_CACHE_PATH=/tmp/sumi-mac-clang-cache \
  SWIFTPM_MODULECACHE_OVERRIDE=/tmp/sumi-mac-spm-cache \
  COPYFILE_DISABLE=1 \
  swift test --disable-sandbox --package-path SumiMac
```

### 2026-11-27 核账草稿保护（0.3）

- 编辑现有草稿时保留原始流水 UUID、原值、精确时间，以及编辑区未显示的转账目标、标签、关联和金额明细。
- 演示草稿单独保存。打开备份后仍使用原来的正式草稿文件，不迁移或覆写已有草稿。
- 草稿文件不可读或已被另一个窗口更新时拒绝保存，不覆盖它。本功能不写入原账本、不生成手机回写、不启用同步。
