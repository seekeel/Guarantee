;; Guarantee - Product Warranty Claim Escrow
;; Defect verification triggers repair or replacement funds
;; without manufacturer runaround.
;;
;; Flow:
;;   1. Manufacturer registers a product and funds a warranty escrow pool.
;;   2. Buyer registers a purchase (links serial number to their principal).
;;   3. Buyer files a warranty claim describing the defect.
;;   4. A neutral verifier (assigned by the contract owner or the manufacturer)
;;      inspects and either approves or rejects the claim.
;;   5. On approval the escrow releases the claim payout to the buyer.
;;   6. If the manufacturer disputes an approval, the contract owner acts as
;;      final arbiter.
;;   7. Expired or rejected claims can be closed; unused escrow can be
;;      reclaimed by the manufacturer after the product warranty window closes.

;; ---------------------------------------------------------------------------
;; Constants
;; ---------------------------------------------------------------------------

(define-constant CONTRACT-OWNER tx-sender)

(define-constant ERR-NOT-AUTHORIZED          (err u100))
(define-constant ERR-PRODUCT-NOT-FOUND       (err u101))
(define-constant ERR-PRODUCT-EXISTS          (err u102))
(define-constant ERR-PURCHASE-NOT-FOUND      (err u103))
(define-constant ERR-PURCHASE-EXISTS         (err u104))
(define-constant ERR-CLAIM-NOT-FOUND         (err u105))
(define-constant ERR-CLAIM-EXISTS            (err u106))
(define-constant ERR-WARRANTY-EXPIRED        (err u107))
(define-constant ERR-WARRANTY-ACTIVE         (err u108))
(define-constant ERR-INSUFFICIENT-ESCROW     (err u109))
(define-constant ERR-INVALID-AMOUNT          (err u110))
(define-constant ERR-INVALID-STATUS          (err u111))
(define-constant ERR-VERIFIER-NOT-FOUND      (err u112))
(define-constant ERR-ALREADY-VERIFIER        (err u113))
(define-constant ERR-TRANSFER-FAILED         (err u114))
(define-constant ERR-INVALID-DURATION        (err u115))
(define-constant ERR-SELF-ACTION             (err u116))

;; Claim status codes
(define-constant STATUS-OPEN       u0)
(define-constant STATUS-VERIFIED   u1)
(define-constant STATUS-REJECTED   u2)
(define-constant STATUS-PAID       u3)
(define-constant STATUS-DISPUTED   u4)
(define-constant STATUS-RESOLVED   u5)
(define-constant STATUS-CLOSED     u6)

;; Minimum warranty escrow deposit (1 STX in micro-STX)
(define-constant MIN-ESCROW-DEPOSIT u1000000)

;; ---------------------------------------------------------------------------
;; Data maps and variables
;; ---------------------------------------------------------------------------

;; Tracks the next auto-increment IDs
(define-data-var next-product-id  uint u1)
(define-data-var next-purchase-id uint u1)
(define-data-var next-claim-id    uint u1)

;; Approved verifiers (neutral third-party inspectors)
(define-map verifiers principal bool)

;; Products registered by manufacturers
;;   product-id -> product data
(define-map products uint {
    manufacturer:       principal,
    name:               (string-ascii 64),
    warranty-blocks:    uint,       ;; warranty length in Stacks blocks
    payout-per-claim:   uint,       ;; micro-STX released per approved claim
    escrow-balance:     uint,       ;; total micro-STX held in escrow
    total-claims:       uint,
    active:             bool
})

;; Index: manufacturer -> list of product IDs (up to 20 products per mfr)
(define-map manufacturer-products principal (list 20 uint))

;; Purchases: link a serial number (buyer-supplied string) to a buyer
;;   purchase-id -> purchase data
(define-map purchases uint {
    product-id:     uint,
    buyer:          principal,
    serial-number:  (string-ascii 64),
    purchase-block: uint,
    claimed:        bool
})

;; Reverse index: (product-id, serial-number) -> purchase-id
(define-map serial-to-purchase { product-id: uint, serial: (string-ascii 64) } uint)

;; Claims filed by buyers
;;   claim-id -> claim data
(define-map claims uint {
    purchase-id:    uint,
    product-id:     uint,
    claimant:       principal,
    description:    (string-ascii 256),
    filed-block:    uint,
    status:         uint,           ;; STATUS-* constant
    verifier:       (optional principal),
    resolution:     (string-ascii 128),
    payout-amount:  uint
})

;; Index: purchase-id -> claim-id (one active claim per purchase at a time)
(define-map purchase-to-claim uint uint)

;; ---------------------------------------------------------------------------
;; Read-only helpers
;; ---------------------------------------------------------------------------

(define-read-only (get-product (product-id uint))
    (map-get? products product-id)
)

(define-read-only (get-purchase (purchase-id uint))
    (map-get? purchases purchase-id)
)

(define-read-only (get-claim (claim-id uint))
    (map-get? claims claim-id)
)

(define-read-only (get-claim-by-purchase (purchase-id uint))
    (match (map-get? purchase-to-claim purchase-id)
        cid (map-get? claims cid)
        none
    )
)

(define-read-only (is-verifier (addr principal))
    (default-to false (map-get? verifiers addr))
)

(define-read-only (is-warranty-valid (purchase-id uint))
    (match (map-get? purchases purchase-id)
        purchase
            (match (map-get? products (get product-id purchase))
                product
                    (< stacks-block-height
                       (+ (get purchase-block purchase)
                          (get warranty-blocks product)))
                false)
        false)
)

(define-read-only (get-manufacturer-products (manufacturer principal))
    (default-to (list) (map-get? manufacturer-products manufacturer))
)

(define-read-only (get-next-ids)
    {
        next-product-id:  (var-get next-product-id),
        next-purchase-id: (var-get next-purchase-id),
        next-claim-id:    (var-get next-claim-id)
    }
)

;; ---------------------------------------------------------------------------
;; Admin: verifier management
;; ---------------------------------------------------------------------------

(define-public (add-verifier (addr principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (not (is-eq addr CONTRACT-OWNER)) ERR-SELF-ACTION)
        (asserts! (is-none (map-get? verifiers addr)) ERR-ALREADY-VERIFIER)
        (ok (map-set verifiers addr true))
    )
)

(define-public (remove-verifier (addr principal))
    (begin
        (asserts! (is-eq tx-sender CONTRACT-OWNER) ERR-NOT-AUTHORIZED)
        (asserts! (is-some (map-get? verifiers addr)) ERR-VERIFIER-NOT-FOUND)
        (ok (map-delete verifiers addr))
    )
)

;; ---------------------------------------------------------------------------
;; Manufacturer: register a product and fund escrow
;; ---------------------------------------------------------------------------

;; Register a new product with an initial escrow deposit.
;; warranty-blocks : number of Stacks blocks the warranty lasts
;; payout-per-claim: micro-STX to release to the buyer per approved claim
;; escrow-deposit  : micro-STX sent now (must be >= MIN-ESCROW-DEPOSIT)
(define-public (register-product
    (name               (string-ascii 64))
    (warranty-blocks    uint)
    (payout-per-claim   uint)
    (escrow-deposit     uint))
    (let (
        (pid (var-get next-product-id))
        (existing-list (default-to (list) (map-get? manufacturer-products tx-sender)))
    )
        (asserts! (> warranty-blocks u0)                 ERR-INVALID-DURATION)
        (asserts! (> payout-per-claim u0)                ERR-INVALID-AMOUNT)
        (asserts! (>= escrow-deposit MIN-ESCROW-DEPOSIT) ERR-INVALID-AMOUNT)
        ;; Transfer escrow deposit from manufacturer to contract
        (try! (stx-transfer? escrow-deposit tx-sender (as-contract tx-sender)))
        ;; Record product
        (map-set products pid {
            manufacturer:       tx-sender,
            name:               name,
            warranty-blocks:    warranty-blocks,
            payout-per-claim:   payout-per-claim,
            escrow-balance:     escrow-deposit,
            total-claims:       u0,
            active:             true
        })
        ;; Update manufacturer index (silently ignores overflow past 20)
        (map-set manufacturer-products tx-sender
            (unwrap-panic (as-max-len? (append existing-list pid) u20)))
        (var-set next-product-id (+ pid u1))
        (ok pid)
    )
)

;; Manufacturer tops up the escrow pool for an existing product.
(define-public (top-up-escrow (product-id uint) (amount uint))
    (let (
        (product (unwrap! (map-get? products product-id) ERR-PRODUCT-NOT-FOUND))
    )
        (asserts! (is-eq tx-sender (get manufacturer product)) ERR-NOT-AUTHORIZED)
        (asserts! (> amount u0)                                ERR-INVALID-AMOUNT)
        (try! (stx-transfer? amount tx-sender (as-contract tx-sender)))
        (map-set products product-id
            (merge product { escrow-balance: (+ (get escrow-balance product) amount) }))
        (ok (+ (get escrow-balance product) amount))
    )
)

;; Manufacturer reclaims leftover escrow after deactivating the product.
;; Caller must ensure no outstanding OPEN or VERIFIED claims exist first.
(define-public (deactivate-and-reclaim (product-id uint))
    (let (
        (product (unwrap! (map-get? products product-id) ERR-PRODUCT-NOT-FOUND))
        (balance (get escrow-balance product))
    )
        (asserts! (is-eq tx-sender (get manufacturer product)) ERR-NOT-AUTHORIZED)
        (asserts! (get active product)                         ERR-INVALID-STATUS)
        (map-set products product-id
            (merge product { active: false, escrow-balance: u0 }))
        (if (> balance u0)
            (try! (as-contract (stx-transfer? balance tx-sender (get manufacturer product))))
            true
        )
        (ok balance)
    )
)

;; ---------------------------------------------------------------------------
;; Buyer: register a purchase
;; ---------------------------------------------------------------------------

;; Register the purchase of a product identified by its serial number.
;; The serial number must be unique per product.
(define-public (register-purchase
    (product-id     uint)
    (serial-number  (string-ascii 64)))
    (let (
        (pid  (var-get next-purchase-id))
        (skey { product-id: product-id, serial: serial-number })
    )
        (asserts! (is-some (map-get? products product-id))     ERR-PRODUCT-NOT-FOUND)
        (asserts! (is-none (map-get? serial-to-purchase skey)) ERR-PURCHASE-EXISTS)
        (map-set purchases pid {
            product-id:     product-id,
            buyer:          tx-sender,
            serial-number:  serial-number,
            purchase-block: stacks-block-height,
            claimed:        false
        })
        (map-set serial-to-purchase skey pid)
        (var-set next-purchase-id (+ pid u1))
        (ok pid)
    )
)

;; ---------------------------------------------------------------------------
;; Buyer: file a warranty claim
;; ---------------------------------------------------------------------------

(define-public (file-claim
    (purchase-id uint)
    (description (string-ascii 256)))
    (let (
        (purchase (unwrap! (map-get? purchases purchase-id) ERR-PURCHASE-NOT-FOUND))
        (cid      (var-get next-claim-id))
        (product  (unwrap! (map-get? products (get product-id purchase))
                           ERR-PRODUCT-NOT-FOUND))
    )
        ;; Only the registered buyer may file
        (asserts! (is-eq tx-sender (get buyer purchase))      ERR-NOT-AUTHORIZED)
        ;; No duplicate open claim for the same purchase
        (asserts! (is-none (map-get? purchase-to-claim purchase-id)) ERR-CLAIM-EXISTS)
        ;; Warranty must still be active
        (asserts! (is-warranty-valid purchase-id)             ERR-WARRANTY-EXPIRED)
        ;; Product must be active
        (asserts! (get active product)                        ERR-INVALID-STATUS)
        ;; Enough escrow to cover the payout
        (asserts! (>= (get escrow-balance product)
                      (get payout-per-claim product))         ERR-INSUFFICIENT-ESCROW)
        ;; Record claim
        (map-set claims cid {
            purchase-id:   purchase-id,
            product-id:    (get product-id purchase),
            claimant:      tx-sender,
            description:   description,
            filed-block:   stacks-block-height,
            status:        STATUS-OPEN,
            verifier:      none,
            resolution:    "",
            payout-amount: (get payout-per-claim product)
        })
        (map-set purchase-to-claim purchase-id cid)
        ;; Increment total claims on product
        (map-set products (get product-id purchase)
            (merge product { total-claims: (+ (get total-claims product) u1) }))
        (var-set next-claim-id (+ cid u1))
        (ok cid)
    )
)

;; ---------------------------------------------------------------------------
;; Verifier: approve or reject a claim
;; ---------------------------------------------------------------------------

(define-public (verify-claim
    (claim-id   uint)
    (approved   bool)
    (resolution (string-ascii 128)))
    (let (
        (claim   (unwrap! (map-get? claims claim-id)  ERR-CLAIM-NOT-FOUND))
        (product (unwrap! (map-get? products (get product-id claim))
                          ERR-PRODUCT-NOT-FOUND))
    )
        (asserts! (is-verifier tx-sender)                ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status claim) STATUS-OPEN) ERR-INVALID-STATUS)
        (if approved
            ;; Approve: mark verified, payout reserved until buyer requests it
            (begin
                (map-set claims claim-id (merge claim {
                    status:     STATUS-VERIFIED,
                    verifier:   (some tx-sender),
                    resolution: resolution
                }))
                (ok STATUS-VERIFIED)
            )
            ;; Reject: clear claim slot so buyer may refile a corrected claim
            (begin
                (map-set claims claim-id (merge claim {
                    status:     STATUS-REJECTED,
                    verifier:   (some tx-sender),
                    resolution: resolution
                }))
                (map-delete purchase-to-claim (get purchase-id claim))
                (ok STATUS-REJECTED)
            )
        )
    )
)

;; ---------------------------------------------------------------------------
;; Buyer: request payout after verification
;; ---------------------------------------------------------------------------

(define-public (request-payout (claim-id uint))
    (let (
        (claim   (unwrap! (map-get? claims claim-id)  ERR-CLAIM-NOT-FOUND))
        (product (unwrap! (map-get? products (get product-id claim))
                          ERR-PRODUCT-NOT-FOUND))
        (payout  (get payout-amount claim))
    )
        (asserts! (is-eq tx-sender (get claimant claim))     ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status claim) STATUS-VERIFIED) ERR-INVALID-STATUS)
        (asserts! (>= (get escrow-balance product) payout)   ERR-INSUFFICIENT-ESCROW)
        ;; Deduct from escrow and transfer to buyer
        (map-set products (get product-id claim)
            (merge product { escrow-balance: (- (get escrow-balance product) payout) }))
        (try! (as-contract (stx-transfer? payout tx-sender (get claimant claim))))
        ;; Mark claim paid and release purchase slot
        (map-set claims claim-id (merge claim { status: STATUS-PAID }))
        (map-delete purchase-to-claim (get purchase-id claim))
        (ok payout)
    )
)

;; ---------------------------------------------------------------------------
;; Manufacturer: dispute a verified (but unpaid) claim
;; ---------------------------------------------------------------------------

(define-public (dispute-claim (claim-id uint) (reason (string-ascii 128)))
    (let (
        (claim   (unwrap! (map-get? claims claim-id)  ERR-CLAIM-NOT-FOUND))
        (product (unwrap! (map-get? products (get product-id claim))
                          ERR-PRODUCT-NOT-FOUND))
    )
        (asserts! (is-eq tx-sender (get manufacturer product)) ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status claim) STATUS-VERIFIED)   ERR-INVALID-STATUS)
        (map-set claims claim-id (merge claim {
            status:     STATUS-DISPUTED,
            resolution: reason
        }))
        (ok STATUS-DISPUTED)
    )
)

;; ---------------------------------------------------------------------------
;; Contract owner: arbitrate a disputed claim
;; ---------------------------------------------------------------------------

;; favor-buyer = true  -> pay out and mark RESOLVED
;; favor-buyer = false -> side with manufacturer, mark CLOSED
(define-public (arbitrate-claim
    (claim-id    uint)
    (favor-buyer bool)
    (resolution  (string-ascii 128)))
    (let (
        (claim   (unwrap! (map-get? claims claim-id)  ERR-CLAIM-NOT-FOUND))
        (product (unwrap! (map-get? products (get product-id claim))
                          ERR-PRODUCT-NOT-FOUND))
        (payout  (get payout-amount claim))
    )
        (asserts! (is-eq tx-sender CONTRACT-OWNER)              ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status claim) STATUS-DISPUTED)    ERR-INVALID-STATUS)
        (if favor-buyer
            (begin
                (asserts! (>= (get escrow-balance product) payout) ERR-INSUFFICIENT-ESCROW)
                (map-set products (get product-id claim)
                    (merge product {
                        escrow-balance: (- (get escrow-balance product) payout)
                    }))
                (try! (as-contract (stx-transfer? payout tx-sender (get claimant claim))))
                (map-set claims claim-id (merge claim {
                    status:     STATUS-RESOLVED,
                    resolution: resolution
                }))
                (map-delete purchase-to-claim (get purchase-id claim))
                (ok STATUS-RESOLVED)
            )
            (begin
                (map-set claims claim-id (merge claim {
                    status:     STATUS-CLOSED,
                    resolution: resolution
                }))
                (map-delete purchase-to-claim (get purchase-id claim))
                (ok STATUS-CLOSED)
            )
        )
    )
)

;; ---------------------------------------------------------------------------
;; Buyer: manually close a rejected claim record
;; ---------------------------------------------------------------------------

(define-public (close-claim (claim-id uint))
    (let (
        (claim (unwrap! (map-get? claims claim-id) ERR-CLAIM-NOT-FOUND))
    )
        (asserts! (is-eq tx-sender (get claimant claim))     ERR-NOT-AUTHORIZED)
        (asserts! (is-eq (get status claim) STATUS-REJECTED) ERR-INVALID-STATUS)
        (map-set claims claim-id (merge claim { status: STATUS-CLOSED }))
        (ok STATUS-CLOSED)
    )
)
