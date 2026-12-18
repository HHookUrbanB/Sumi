#!/usr/bin/env python3
"""Export a copied legacy Sumi SwiftData SQLite store to the current v7 JSON shape.

The SQLite connection is read-only/query-only. This tool refuses incomplete references,
unknown transaction kinds, invalid UUIDs, and un-decodable tag archives.
"""

from __future__ import annotations

import argparse
import datetime as dt
import hashlib
import json
import plistlib
import sqlite3
import uuid
from collections import Counter, defaultdict
from pathlib import Path

CORE_DATA_EPOCH = dt.datetime(2001, 1, 1, tzinfo=dt.timezone.utc)
SUPPORTED_KINDS = {
    "expense", "income", "transfer", "refund", "reimbursement",
    "investmentIncome", "openingBalance", "sharedContribution", "sharedYield",
}


def iso8601(value: float | int | None) -> str | None:
    if value is None:
        return None
    moment = CORE_DATA_EPOCH + dt.timedelta(seconds=float(value))
    if moment.microsecond:
        return moment.isoformat(timespec="milliseconds").replace("+00:00", "Z")
    return moment.isoformat(timespec="seconds").replace("+00:00", "Z")


def uuid_text(blob: bytes | None) -> str | None:
    if blob is None:
        return None
    if len(blob) != 16:
        raise ValueError(f"invalid UUID blob length: {len(blob)}")
    return str(uuid.UUID(bytes=blob)).upper()


def decode_tag_ids(blob: bytes | None) -> list[str]:
    if blob is None:
        return []
    archive = plistlib.loads(blob)
    objects = archive["$objects"]

    def dereference(value):
        if isinstance(value, plistlib.UID):
            return objects[value.data]
        return value

    root = dereference(archive["$top"]["root"])
    result: list[str] = []
    for ref in root.get("NS.objects", []):
        item = dereference(ref)
        raw = item.get("NS.uuidbytes")
        if not isinstance(raw, bytes) or len(raw) != 16:
            raise ValueError("invalid UUID in archived tagIDs")
        result.append(str(uuid.UUID(bytes=raw)).upper())
    return result


def rows(connection: sqlite3.Connection, table: str):
    return connection.execute(f"SELECT * FROM {table} ORDER BY Z_PK").fetchall()


def file_sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def export(source: Path, destination: Path, label_time: str) -> dict:
    # Read-only but not immutable: immutable=1 makes SQLite skip the -wal file,
    # so changes not yet checkpointed into the main file would be missed.
    connection = sqlite3.connect(f"file:{source}?mode=ro", uri=True)
    connection.row_factory = sqlite3.Row
    connection.execute("PRAGMA query_only=ON")

    ledgers = [{
        "id": uuid_text(row["ZID"]), "name": row["ZNAME"] or "",
        "createdAt": iso8601(row["ZCREATEDAT"]), "isArchived": bool(row["ZISARCHIVED"]),
    } for row in rows(connection, "ZLEDGER")]

    accounts = [{
        "id": uuid_text(row["ZID"]), "name": row["ZNAME"] or "", "kind": row["ZKINDRAWVALUE"],
        "currencyCode": row["ZCURRENCYCODE"], "createdAt": iso8601(row["ZCREATEDAT"]),
        "isArchived": bool(row["ZISARCHIVED"]), "balanceAnchorMinor": row["ZBALANCEANCHORMINOR"],
        "balanceAnchorDate": iso8601(row["ZBALANCEANCHORDATE"]), "balanceAnchorSource": row["ZBALANCEANCHORSOURCE"],
        "sortOrder": row["ZSORTORDER"] or 0, "historicalOpeningMinor": row["ZHISTORICALOPENINGMINOR"],
        "historicalOpeningCurrencyCode": row["ZHISTORICALOPENINGCURRENCYCODE"],
        "historicalOpeningSource": row["ZHISTORICALOPENINGSOURCE"],
        "includeInAssets": None, "isHiddenFromOverview": None, "iconSystemName": None,
    } for row in rows(connection, "ZACCOUNT")]

    categories = [{
        "id": uuid_text(row["ZID"]), "name": row["ZNAME"] or "", "kind": row["ZKINDRAWVALUE"],
        "parentCategoryID": uuid_text(row["ZPARENTCATEGORYID"]), "ledgerID": None,
        "createdAt": iso8601(row["ZCREATEDAT"]), "isArchived": bool(row["ZISARCHIVED"]),
    } for row in rows(connection, "ZLEDGERCATEGORY")]

    tags = [{
        "id": uuid_text(row["ZID"]), "name": row["ZNAME"] or "",
        "createdAt": iso8601(row["ZCREATEDAT"]), "isArchived": bool(row["ZISARCHIVED"]),
    } for row in rows(connection, "ZSUMITAG")]

    ledger_ids = {item["id"] for item in ledgers}
    account_ids = {item["id"] for item in accounts}
    category_ids = {item["id"] for item in categories}
    tag_ids = {item["id"] for item in tags}
    transactions = []
    seen_ids: set[str] = set()
    for row in rows(connection, "ZSUMITRANSACTION"):
        transaction_id = uuid_text(row["ZID"])
        if transaction_id in seen_ids:
            raise ValueError(f"duplicate transaction id: {transaction_id}")
        seen_ids.add(transaction_id)
        kind = row["ZKINDRAWVALUE"]
        if kind not in SUPPORTED_KINDS:
            raise ValueError(f"unsupported transaction kind: {kind}")
        ledger_id = uuid_text(row["ZLEDGERID"])
        account_id = uuid_text(row["ZACCOUNTID"])
        category_id = uuid_text(row["ZCATEGORYID"])
        destination_account_id = uuid_text(row["ZDESTINATIONACCOUNTID"])
        decoded_tags = decode_tag_ids(row["ZTAGIDS"])
        if ledger_id not in ledger_ids:
            raise ValueError(f"missing ledger for transaction {transaction_id}")
        if account_id not in account_ids or (destination_account_id and destination_account_id not in account_ids):
            raise ValueError(f"missing account for transaction {transaction_id}")
        if category_id and category_id not in category_ids:
            raise ValueError(f"missing category for transaction {transaction_id}")
        if any(tag_id not in tag_ids for tag_id in decoded_tags):
            raise ValueError(f"missing tag for transaction {transaction_id}")
        if row["ZAMOUNTMINOR"] < 0:
            raise ValueError(f"negative stored amount for transaction {transaction_id}")
        transactions.append({
            "id": transaction_id, "kind": kind, "occurredAt": iso8601(row["ZOCCURREDAT"]),
            "amountMinor": row["ZAMOUNTMINOR"], "currencyCode": row["ZCURRENCYCODE"],
            "ledgerID": ledger_id, "accountID": account_id, "destinationAccountID": destination_account_id,
            "destinationAmountMinor": row["ZDESTINATIONAMOUNTMINOR"],
            "destinationCurrencyCode": row["ZDESTINATIONCURRENCYCODE"],
            "destinationOccurredAt": iso8601(row["ZDESTINATIONOCCURREDAT"]),
            "destinationSourceFingerprint": row["ZDESTINATIONSOURCEFINGERPRINT"],
            "categoryID": category_id, "tagIDs": decoded_tags,
            "relatedTransactionID": uuid_text(row["ZRELATEDTRANSACTIONID"]),
            "transferGroupID": uuid_text(row["ZTRANSFERGROUPID"]),
            "counterparty": row["ZCOUNTERPARTY"] or "", "note": row["ZNOTE"] or "",
            "sourceFingerprint": row["ZSOURCEFINGERPRINT"],
            "createdAt": iso8601(row["ZCREATEDAT"]), "updatedAt": iso8601(row["ZUPDATEDAT"]),
        })
    connection.close()

    payload = {
        "version": 7, "createdAt": label_time, "ledgers": ledgers, "accounts": accounts,
        "categories": categories, "tags": tags, "transactions": transactions,
        "cryptoAccounts": [], "cryptoTransactions": [], "creditPaymentAllocations": [],
        "creditStatementConfirmations": [], "octopusCardProfiles": [], "yieldConfigurations": [],
        "yieldReviewRecords": [], "transactionReviewRecords": [], "categoryAliases": [],
        "categoryMerges": [], "categoryRenames": [], "loanCases": [], "loanPayments": [],
        "recoveryLinks": [], "commuteTemplates": [], "commutePostings": [],
        "transactionComponents": [], "linkedCashAdjustments": [], "installmentPlans": [],
        "installmentPlanRevisions": [],
    }
    destination.parent.mkdir(parents=True, exist_ok=True)
    with destination.open("w", encoding="utf-8") as handle:
        json.dump(payload, handle, ensure_ascii=False, separators=(",", ":"))

    by_kind = Counter(item["kind"] for item in transactions)
    by_currency_kind: dict[str, dict[str, dict[str, int]]] = defaultdict(dict)
    for item in transactions:
        key = item["currencyCode"]
        kind = item["kind"]
        current = by_currency_kind[key].setdefault(kind, {"count": 0, "amountMinor": 0})
        current["count"] += 1
        current["amountMinor"] += item["amountMinor"]
    dates = [item["occurredAt"] for item in transactions]
    return {
        "sourceSHA256": file_sha256(source), "exportSHA256": file_sha256(destination),
        "ledgerCount": len(ledgers), "accountCount": len(accounts), "categoryCount": len(categories),
        "tagCount": len(tags), "transactionCount": len(transactions),
        "minimumOccurredAt": min(dates) if dates else None, "maximumOccurredAt": max(dates) if dates else None,
        "byKind": dict(sorted(by_kind.items())), "byCurrencyAndKind": dict(sorted(by_currency_kind.items())),
    }


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination", type=Path)
    parser.add_argument("--captured-at", required=True)
    arguments = parser.parse_args()
    print(json.dumps(export(arguments.source.resolve(), arguments.destination.resolve(), arguments.captured_at), ensure_ascii=False, sort_keys=True))


if __name__ == "__main__":
    main()
