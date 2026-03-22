# Guarantee

A Stacks smart contract that turns product warranty claims into a trustless escrow process. Manufacturers fund a warranty pool on-chain; when a neutral verifier confirms a defect, the buyer receives repair or replacement funds directly — no manufacturer runaround, no intermediaries.

---

## Table of Contents

- [Overview](#overview)
- [How It Works](#how-it-works)
- [Features](#features)
- [Contract Architecture](#contract-architecture)
  - [Status Codes](#status-codes)
  - [Data Structures](#data-structures)
- [Contract Functions](#contract-functions)
  - [Read-Only Functions](#read-only-functions)
  - [Admin Functions](#admin-functions)
  - [Manufacturer Functions](#manufacturer-functions)
  - [Buyer Functions](#buyer-functions)
  - [Verifier Functions](#verifier-functions)
  - [Arbitration Functions](#arbitration-functions)
- [Error Reference](#error-reference)
- [Installation](#installation)
- [Deployment](#deployment)
- [Usage Examples](#usage-examples)
- [Security Considerations](#security-considerations)

---

## Overview

Guarantee is a product warranty claim escrow contract written in Clarity for the Stacks blockchain. Manufacturers deposit STX into a per-product escrow pool when they register a product. Buyers register their purchases on-chain by serial number. When a defect occurs, the buyer files a claim; a pre-approved neutral verifier inspects and approves or rejects it. Approved claims release a fixed STX payout directly to the buyer. Disputed approvals escalate to the contract owner for final arbitration.

---

## How It Works

```
Manufacturer                 Buyer                    Verifier             Contract Owner
     |                         |                          |                      |
     | register-product        |                          |                      |
     | (fund escrow)           |                          |                      |
     |------------------------>|                          |                      |
     |                         | register-purchase        |                      |
     |                         | (serial number)          |                      |
     |                         |                          |                      |
     |                         | file-claim               |                      |
     |                         | (describe defect)        |                      |
     |                         |------------------------->|                      |
     |                         |                          | verify-claim         |
     |                         |                          | (approve/reject)     |
     |                         |<-------------------------|                      |
     |                         | request-payout           |                      |
     |                         | (on approval)            |                      |
     |                         |                          |                      |
     | dispute-claim           |                          |                      |
     | (if disagreement)       |                          |                      |
     |---------------------------------------------------------------->|
     |                         |                          |  arbitrate-claim     |
     |                         |                          |  (final ruling)      |
     |                         |<-------------------------------------------------|
```

1. **Manufacturer** calls `register-product` with a name, warranty duration in blocks, per-claim payout amount, and an initial escrow deposit.
2. **Buyer** calls `register-purchase` with the product ID and their unit's serial number.
3. **Buyer** calls `file-claim` describing the defect while the warranty is still active.
4. **Verifier** (approved by the contract owner) calls `verify-claim` to approve or reject the claim.
5. **Buyer** calls `request-payout` after a successful verification; escrow transfers STX directly to the buyer.
6. **Manufacturer** may call `dispute-claim` before payout if they contest the verification.
7. **Contract owner** calls `arbitrate-claim` to resolve disputes, either paying the buyer or closing the claim.

---

## Features

- Trustless escrow — warranty funds are locked in the contract at product registration time.
- Per-product escrow pools with configurable payout amounts and warranty durations measured in Stacks blocks.
- Serial-number deduplication prevents the same unit from being registered twice.
- One active claim per purchase at a time; rejected claims free the slot so the buyer may refile.
- Neutral third-party verifier registry managed by the contract owner.
- Three-party dispute resolution: manufacturer disputes, contract owner arbitrates.
- Manufacturers can top up escrow at any time and reclaim unused funds after deactivating a product.
- Full set of read-only getters for front-end integration and off-chain indexing.

---

## Contract Architecture

### Status Codes

| Constant | Value | Meaning |
|---|---|---|
| `STATUS-OPEN` | `0` | Claim filed, awaiting verifier |
| `STATUS-VERIFIED` | `1` | Verifier approved; payout available |
| `STATUS-REJECTED` | `2` | Verifier rejected the claim |
| `STATUS-PAID` | `3` | Payout transferred to buyer |
| `STATUS-DISPUTED` | `4` | Manufacturer contested a verified claim |
| `STATUS-RESOLVED` | `5` | Arbitration found in favor of buyer |
| `STATUS-CLOSED` | `6` | Claim closed without payout |

### Data Structures

**products** map (`uint` -> record)

| Field | Type | Description |
|---|---|---|
| `manufacturer` | `principal` | Address that registered the product |
| `name` | `string-ascii 64` | Human-readable product name |
| `warranty-blocks` | `uint` | Warranty duration in Stacks blocks |
| `payout-per-claim` | `uint` | micro-STX released per approved claim |
| `escrow-balance` | `uint` | Current micro-STX held in escrow |
| `total-claims` | `uint` | Lifetime claim count |
| `active` | `bool` | Whether the product is still active |

**purchases** map (`uint` -> record)

| Field | Type | Description |
|---|---|---|
| `product-id` | `uint` | Reference to the registered product |
| `buyer` | `principal` | Address of the registered purchaser |
| `serial-number` | `string-ascii 64` | Unit's unique serial number |
| `purchase-block` | `uint` | Block height at registration (warranty start) |
| `claimed` | `bool` | Whether a claim has been filed |

**claims** map (`uint` -> record)

| Field | Type | Description |
|---|---|---|
| `purchase-id` | `uint` | Reference to the associated purchase |
| `product-id` | `uint` | Reference to the product |
| `claimant` | `principal` | Address of the buyer filing the claim |
| `description` | `string-ascii 256` | Defect description |
| `filed-block` | `uint` | Block height when the claim was filed |
| `status` | `uint` | Current claim status (see status codes) |
| `verifier` | `optional principal` | Verifier who acted on the claim |
| `resolution` | `string-ascii 128` | Verifier or arbitrator notes |
| `payout-amount` | `uint` | micro-STX amount locked for this claim |

---

## Contract Functions

### Read-Only Functions

#### `get-product`

```clarity
(get-product (product-id uint))
```

Returns the full product record for a given product ID, or `none` if not found.

| Parameter | Type | Description |
|---|---|---|
| `product-id` | `uint` | The product's auto-incremented ID |

---

#### `get-purchase`

```clarity
(get-purchase (purchase-id uint))
```

Returns the full purchase record for a given purchase ID, or `none` if not found.

| Parameter | Type | Description |
|---|---|---|
| `purchase-id` | `uint` | The purchase's auto-incremented ID |

---

#### `get-claim`

```clarity
(get-claim (claim-id uint))
```

Returns the full claim record for a given claim ID, or `none` if not found.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The claim's auto-incremented ID |

---

#### `get-claim-by-purchase`

```clarity
(get-claim-by-purchase (purchase-id uint))
```

Returns the active claim record associated with a purchase ID, or `none` if no claim exists for that purchase.

| Parameter | Type | Description |
|---|---|---|
| `purchase-id` | `uint` | The purchase ID to look up |

---

#### `is-verifier`

```clarity
(is-verifier (addr principal))
```

Returns `true` if the given address is a registered verifier, `false` otherwise.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | Address to check |

---

#### `is-warranty-valid`

```clarity
(is-warranty-valid (purchase-id uint))
```

Returns `true` if the warranty for a given purchase has not yet expired based on the current block height.

| Parameter | Type | Description |
|---|---|---|
| `purchase-id` | `uint` | The purchase ID to check |

---

#### `get-manufacturer-products`

```clarity
(get-manufacturer-products (manufacturer principal))
```

Returns a list of product IDs registered by a given manufacturer (up to 20 entries).

| Parameter | Type | Description |
|---|---|---|
| `manufacturer` | `principal` | The manufacturer's address |

---

#### `get-next-ids`

```clarity
(get-next-ids)
```

Returns a map containing the next auto-increment values for `next-product-id`, `next-purchase-id`, and `next-claim-id`. Useful for predicting IDs before submitting a transaction.

---

### Admin Functions

These functions are restricted to the `CONTRACT-OWNER` (the principal that deployed the contract).

#### `add-verifier`

```clarity
(add-verifier (addr principal))
```

Adds a principal to the approved verifier registry.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | Address to approve as a verifier |

Returns `(ok true)` on success.

Errors: `ERR-NOT-AUTHORIZED`, `ERR-SELF-ACTION`, `ERR-ALREADY-VERIFIER`

---

#### `remove-verifier`

```clarity
(remove-verifier (addr principal))
```

Removes a principal from the approved verifier registry.

| Parameter | Type | Description |
|---|---|---|
| `addr` | `principal` | Verifier address to remove |

Returns `(ok true)` on success.

Errors: `ERR-NOT-AUTHORIZED`, `ERR-VERIFIER-NOT-FOUND`

---

### Manufacturer Functions

#### `register-product`

```clarity
(register-product
  (name            (string-ascii 64))
  (warranty-blocks uint)
  (payout-per-claim uint)
  (escrow-deposit  uint))
```

Registers a new product and deposits the initial warranty escrow. The escrow deposit must be at least `1,000,000` micro-STX (1 STX). STX is transferred from the caller to the contract at the time of registration.

| Parameter | Type | Description |
|---|---|---|
| `name` | `string-ascii 64` | Human-readable product name |
| `warranty-blocks` | `uint` | Warranty length in Stacks blocks |
| `payout-per-claim` | `uint` | micro-STX to release per approved claim |
| `escrow-deposit` | `uint` | Initial micro-STX deposit (min 1,000,000) |

Returns `(ok product-id)` on success.

Errors: `ERR-INVALID-DURATION`, `ERR-INVALID-AMOUNT`, `ERR-TRANSFER-FAILED`

---

#### `top-up-escrow`

```clarity
(top-up-escrow (product-id uint) (amount uint))
```

Adds additional STX to the escrow pool for an existing product. Only the manufacturer that registered the product may call this function.

| Parameter | Type | Description |
|---|---|---|
| `product-id` | `uint` | Product to top up |
| `amount` | `uint` | micro-STX to add to the escrow balance |

Returns `(ok new-escrow-balance)` on success.

Errors: `ERR-PRODUCT-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-INVALID-AMOUNT`, `ERR-TRANSFER-FAILED`

---

#### `deactivate-and-reclaim`

```clarity
(deactivate-and-reclaim (product-id uint))
```

Deactivates a product and returns the remaining escrow balance to the manufacturer. The manufacturer should verify that no `OPEN` or `VERIFIED` claims exist before calling this function, as any outstanding claims will be unable to receive their payouts once the escrow is zeroed.

| Parameter | Type | Description |
|---|---|---|
| `product-id` | `uint` | Product to deactivate |

Returns `(ok reclaimed-amount)` on success.

Errors: `ERR-PRODUCT-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-INVALID-STATUS`, `ERR-TRANSFER-FAILED`

---

#### `dispute-claim`

```clarity
(dispute-claim (claim-id uint) (reason (string-ascii 128)))
```

Allows the manufacturer to contest a verified but unpaid claim, escalating it to the contract owner for arbitration.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The verified claim to dispute |
| `reason` | `string-ascii 128` | Manufacturer's reason for disputing |

Returns `(ok STATUS-DISPUTED)` on success.

Errors: `ERR-CLAIM-NOT-FOUND`, `ERR-PRODUCT-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-INVALID-STATUS`

---

### Buyer Functions

#### `register-purchase`

```clarity
(register-purchase (product-id uint) (serial-number (string-ascii 64)))
```

Registers a product purchase on-chain. The serial number must be unique for the given product. The block height at registration becomes the warranty start time.

| Parameter | Type | Description |
|---|---|---|
| `product-id` | `uint` | The product being purchased |
| `serial-number` | `string-ascii 64` | The unit's unique serial number |

Returns `(ok purchase-id)` on success.

Errors: `ERR-PRODUCT-NOT-FOUND`, `ERR-PURCHASE-EXISTS`

---

#### `file-claim`

```clarity
(file-claim (purchase-id uint) (description (string-ascii 256)))
```

Files a warranty claim against a registered purchase. The warranty must still be active, the product must be active, and the escrow balance must be sufficient to cover the payout. Only one active claim per purchase is permitted at a time.

| Parameter | Type | Description |
|---|---|---|
| `purchase-id` | `uint` | The purchase against which to file |
| `description` | `string-ascii 256` | Description of the defect or issue |

Returns `(ok claim-id)` on success.

Errors: `ERR-PURCHASE-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-CLAIM-EXISTS`, `ERR-WARRANTY-EXPIRED`, `ERR-INVALID-STATUS`, `ERR-INSUFFICIENT-ESCROW`, `ERR-PRODUCT-NOT-FOUND`

---

#### `request-payout`

```clarity
(request-payout (claim-id uint))
```

Requests the STX payout for a verified claim. The escrow balance is decremented and the payout is transferred directly to the buyer. Can only be called by the claimant after the claim reaches `STATUS-VERIFIED`.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The verified claim to pay out |

Returns `(ok payout-amount)` on success.

Errors: `ERR-CLAIM-NOT-FOUND`, `ERR-PRODUCT-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-INVALID-STATUS`, `ERR-INSUFFICIENT-ESCROW`, `ERR-TRANSFER-FAILED`

---

#### `close-claim`

```clarity
(close-claim (claim-id uint))
```

Allows the buyer to manually close a rejected claim record, freeing the purchase slot to file a new corrected claim if needed.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The rejected claim to close |

Returns `(ok STATUS-CLOSED)` on success.

Errors: `ERR-CLAIM-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-INVALID-STATUS`

---

### Verifier Functions

#### `verify-claim`

```clarity
(verify-claim (claim-id uint) (approved bool) (resolution (string-ascii 128)))
```

Approves or rejects an open warranty claim. Only addresses in the verifier registry may call this function. On rejection the purchase slot is freed so the buyer may refile.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The open claim to act on |
| `approved` | `bool` | `true` to approve, `false` to reject |
| `resolution` | `string-ascii 128` | Verifier notes or inspection findings |

Returns `(ok STATUS-VERIFIED)` or `(ok STATUS-REJECTED)` on success.

Errors: `ERR-CLAIM-NOT-FOUND`, `ERR-PRODUCT-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-INVALID-STATUS`

---

### Arbitration Functions

#### `arbitrate-claim`

```clarity
(arbitrate-claim (claim-id uint) (favor-buyer bool) (resolution (string-ascii 128)))
```

Resolves a disputed claim. Only the contract owner may call this function. If `favor-buyer` is `true`, the payout is transferred to the buyer and the claim is marked `STATUS-RESOLVED`. If `false`, the claim is closed without payout and marked `STATUS-CLOSED`.

| Parameter | Type | Description |
|---|---|---|
| `claim-id` | `uint` | The disputed claim to arbitrate |
| `favor-buyer` | `bool` | `true` to pay the buyer, `false` to side with manufacturer |
| `resolution` | `string-ascii 128` | Arbitration notes and final decision |

Returns `(ok STATUS-RESOLVED)` or `(ok STATUS-CLOSED)` on success.

Errors: `ERR-CLAIM-NOT-FOUND`, `ERR-PRODUCT-NOT-FOUND`, `ERR-NOT-AUTHORIZED`, `ERR-INVALID-STATUS`, `ERR-INSUFFICIENT-ESCROW`, `ERR-TRANSFER-FAILED`

---

## Error Reference

| Constant | Code | Description |
|---|---|---|
| `ERR-NOT-AUTHORIZED` | `u100` | Caller does not have permission for this action |
| `ERR-PRODUCT-NOT-FOUND` | `u101` | No product exists with the given ID |
| `ERR-PRODUCT-EXISTS` | `u102` | Product already registered (unused, reserved) |
| `ERR-PURCHASE-NOT-FOUND` | `u103` | No purchase exists with the given ID |
| `ERR-PURCHASE-EXISTS` | `u104` | A purchase with this serial number already exists |
| `ERR-CLAIM-NOT-FOUND` | `u105` | No claim exists with the given ID |
| `ERR-CLAIM-EXISTS` | `u106` | An active claim already exists for this purchase |
| `ERR-WARRANTY-EXPIRED` | `u107` | The warranty window has passed |
| `ERR-WARRANTY-ACTIVE` | `u108` | The warranty is still active (reserved) |
| `ERR-INSUFFICIENT-ESCROW` | `u109` | Escrow balance too low to cover the payout |
| `ERR-INVALID-AMOUNT` | `u110` | Amount is zero or below the required minimum |
| `ERR-INVALID-STATUS` | `u111` | Claim or product is not in the expected status |
| `ERR-VERIFIER-NOT-FOUND` | `u112` | Address is not a registered verifier |
| `ERR-ALREADY-VERIFIER` | `u113` | Address is already a registered verifier |
| `ERR-TRANSFER-FAILED` | `u114` | STX transfer failed |
| `ERR-INVALID-DURATION` | `u115` | Warranty duration is zero |
| `ERR-SELF-ACTION` | `u116` | Contract owner cannot be added as a verifier |

---

## Installation

### Prerequisites

- [Clarinet](https://github.com/hirosystems/clarinet) v2.0 or later
- [Node.js](https://nodejs.org/) v18 or later (optional, for front-end integration)
- A [Hiro Wallet](https://wallet.hiro.so/) or equivalent Stacks wallet for mainnet/testnet deployment

### Install Clarinet

**macOS (Homebrew)**

```bash
brew install clarinet
```

**Linux / macOS (cargo)**

```bash
cargo install clarinet
```

**Windows**

Download the latest release binary from the [Clarinet releases page](https://github.com/hirosystems/clarinet/releases) and add it to your `PATH`.

Verify the installation:

```bash
clarinet --version
```

### Clone the Repository

```bash
git clone https://github.com/your-org/guarantee.git
cd guarantee
```

### Initialize Clarinet Project (if starting fresh)

```bash
clarinet new guarantee
cd guarantee
```

Place the contract source in `contracts/guarantee.clar`, then register it in `Clarinet.toml`:

```toml
[contracts.guarantee]
path = "contracts/guarantee.clar"
clarity_version = 2
epoch = "2.5"
```

### Check the Contract

```bash
clarinet check
```

### Run Tests

```bash
clarinet test
```

### Open the Clarinet Console

```bash
clarinet console
```

---

## Deployment

### Local Devnet

Start a local Stacks devnet with Clarinet:

```bash
clarinet devnet start
```

Deploy all contracts defined in `Clarinet.toml` automatically when devnet starts. The deployer address is the first account in `settings/Devnet.toml`.

### Testnet

1. Configure your deployer wallet in `settings/Testnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase goes here ..."
```

2. Deploy to testnet:

```bash
clarinet deployments apply --testnet
```

3. Confirm the deployment on the [Stacks testnet explorer](https://explorer.hiro.so/?chain=testnet).

### Mainnet

1. Configure your deployer wallet in `settings/Mainnet.toml`:

```toml
[accounts.deployer]
mnemonic = "your twenty four word mnemonic phrase goes here ..."
```

2. Generate a deployment plan and review it before applying:

```bash
clarinet deployments generate --mainnet
clarinet deployments apply --mainnet
```

3. Confirm the deployment on the [Stacks mainnet explorer](https://explorer.hiro.so/).

> Note: Mainnet deployment requires sufficient STX in the deployer wallet to cover transaction fees plus any initial escrow deposits made at product registration time.

---

## Usage Examples

The following examples use the Clarinet console (`clarinet console`) against a local devnet.

### Add a Verifier

```clarity
(contract-call? .guarantee add-verifier 'ST2JHG361ZXG51QTKY2NQCVBPPRRE2KZB1HR05NNC)
```

### Register a Product

Register a product with a 52,560-block warranty (approximately one year on Stacks mainnet), a 5 STX payout per claim, and a 100 STX initial escrow deposit:

```clarity
(contract-call? .guarantee register-product
  "Widget Pro 3000"
  u52560
  u5000000
  u100000000)
```

### Register a Purchase

```clarity
(contract-call? .guarantee register-purchase u1 "SN-2024-00042")
```

### File a Claim

```clarity
(contract-call? .guarantee file-claim u1 "Screen backlight fails intermittently after 3 months of normal use.")
```

### Verify a Claim (called by the verifier wallet)

```clarity
(contract-call? .guarantee verify-claim u1 true "Inspected unit; confirmed backlight driver fault. Defect is covered.")
```

### Request Payout (called by the buyer wallet)

```clarity
(contract-call? .guarantee request-payout u1)
```

### Top Up Escrow

```clarity
(contract-call? .guarantee top-up-escrow u1 u50000000)
```

### Dispute and Arbitrate

Manufacturer disputes:

```clarity
(contract-call? .guarantee dispute-claim u2 "Damage appears to be physical impact, not a manufacturing defect.")
```

Contract owner arbitrates in favor of the buyer:

```clarity
(contract-call? .guarantee arbitrate-claim u2 true "Review of photographic evidence confirms defect is pre-existing. Payout approved.")
```

---

## Security Considerations

- **Escrow custody**: All STX is held by the contract (`as-contract`). No individual party can withdraw funds outside the defined flows.
- **Warranty expiry is block-based**: Warranty duration is measured in Stacks block height, not wall-clock time. Communicate approximate calendar durations to users.
- **One claim per purchase**: The contract enforces that only one active claim may exist per purchase at a time. Rejected claims must be explicitly closed via `close-claim` before refiling.
- **Manufacturer product cap**: A manufacturer may register at most 20 products. Plan product IDs accordingly if operating at scale.
- **Deactivation risk**: `deactivate-and-reclaim` does not check for outstanding open or verified claims. Manufacturers must audit claim state before reclaiming escrow to avoid leaving buyers unable to collect approved payouts.
- **Verifier trust**: The security of the claim process depends on the integrity of registered verifiers. The contract owner should vet verifiers carefully and remove compromised addresses promptly via `remove-verifier`.
- **Contract owner key security**: The contract owner is the sole arbitrator of disputes and the sole manager of the verifier registry. The deployer key must be secured accordingly.