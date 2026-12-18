#!/usr/bin/env python3
import json
import sqlite3
import sys
import uuid
from collections import defaultdict
from pathlib import Path

store = Path(sys.argv[1]).resolve()
backup_path = Path(sys.argv[2]).resolve()
backup = json.loads(backup_path.read_text(encoding="utf-8"))
transactions = backup["transactions"]
ids = [item["id"].upper() for item in transactions]
if len(ids) != len(set(ids)):
    raise SystemExit("duplicate JSON transaction UUID")

ledger_ids = {item["id"].upper() for item in backup["ledgers"]}
account_ids = {item["id"].upper() for item in backup["accounts"]}
category_ids = {item["id"].upper() for item in backup["categories"]}
tag_ids = {item["id"].upper() for item in backup["tags"]}
transaction_ids = set(ids)

missing = defaultdict(int)
for item in transactions:
    if item["ledgerID"].upper() not in ledger_ids: missing["ledger"] += 1
    if item["accountID"].upper() not in account_ids: missing["account"] += 1
    if item.get("destinationAccountID") and item["destinationAccountID"].upper() not in account_ids: missing["destinationAccount"] += 1
    if item.get("categoryID") and item["categoryID"].upper() not in category_ids: missing["category"] += 1
    if any(value.upper() not in tag_ids for value in item.get("tagIDs", [])): missing["tag"] += 1
    if item.get("relatedTransactionID") and item["relatedTransactionID"].upper() not in transaction_ids: missing["relatedTransaction"] += 1
if missing:
    raise SystemExit(f"broken JSON relationships: {dict(missing)}")

# Not immutable=1: that would skip the -wal file and miss uncheckpointed changes.
connection = sqlite3.connect(f"file:{store}?mode=ro", uri=True)
source_rows = connection.execute("SELECT ZID,ZCURRENCYCODE,ZKINDRAWVALUE,ZAMOUNTMINOR FROM ZSUMITRANSACTION").fetchall()
connection.close()
source_ids = {str(uuid.UUID(bytes=row[0])).upper() for row in source_rows}
if source_ids != transaction_ids:
    raise SystemExit(f"UUID set mismatch: source-only={len(source_ids-transaction_ids)} json-only={len(transaction_ids-source_ids)}")

source_aggregates = defaultdict(lambda: [0, 0])
for _, currency, kind, amount in source_rows:
    source_aggregates[(currency, kind)][0] += 1
    source_aggregates[(currency, kind)][1] += amount
json_aggregates = defaultdict(lambda: [0, 0])
for item in transactions:
    json_aggregates[(item["currencyCode"], item["kind"])][0] += 1
    json_aggregates[(item["currencyCode"], item["kind"])][1] += item["amountMinor"]
if dict(source_aggregates) != dict(json_aggregates):
    raise SystemExit("currency/type aggregate mismatch")

print(json.dumps({
    "status": "PASS", "transactions": len(transactions), "uniqueUUIDs": len(transaction_ids),
    "relationshipErrors": 0, "currencyTypeBuckets": len(json_aggregates),
    "sourceAndJSONUUIDSetsEqual": True, "sourceAndJSONAggregatesEqual": True,
    "auxiliaryCounts": {key: len(backup.get(key) or []) for key in [
        "cryptoAccounts", "cryptoTransactions", "creditPaymentAllocations", "creditStatementConfirmations",
        "octopusCardProfiles", "yieldConfigurations", "yieldReviewRecords", "transactionReviewRecords",
        "categoryAliases", "categoryMerges", "categoryRenames", "loanCases", "loanPayments", "recoveryLinks",
        "commuteTemplates", "commutePostings", "transactionComponents", "linkedCashAdjustments",
        "installmentPlans", "installmentPlanRevisions"
    ]}
}, sort_keys=True))
