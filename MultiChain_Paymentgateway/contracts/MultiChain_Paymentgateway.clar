;; Multi-chain Payment Gateway Smart Contract
;; Accepts payments from Bitcoin, Ethereum, and other networks
;; Settles on Stacks blockchain

;; Constants
(define-constant CONTRACT_OWNER tx-sender)
(define-constant ERR_NOT_AUTHORIZED (err u100))
(define-constant ERR_PAYMENT_NOT_FOUND (err u101))
(define-constant ERR_PAYMENT_ALREADY_SETTLED (err u102))
(define-constant ERR_PAYMENT_EXPIRED (err u103))
(define-constant ERR_INVALID_AMOUNT (err u104))
(define-constant ERR_INVALID_NETWORK (err u105))
(define-constant ERR_ORACLE_NOT_AUTHORIZED (err u106))
(define-constant ERR_INSUFFICIENT_BALANCE (err u107))

;; Data Variables
(define-data-var contract-owner principal tx-sender)
(define-data-var payment-counter uint u0)
(define-data-var treasury-balance uint u0)
(define-data-var fee-percentage uint u250) ;; 2.5% fee (250 basis points)

;; Supported Networks
(define-map supported-networks
  { network-id: uint }
  { 
    name: (string-ascii 20),
    active: bool,
    min-confirmations: uint
  }
)

;; Oracle Management
(define-map authorized-oracles
  { oracle: principal }
  { authorized: bool, network-id: uint }
)

;; Payment Requests
(define-map payment-requests
  { payment-id: uint }
  {
    merchant: principal,
    amount-requested: uint, ;; Amount in STX (microSTX)
    network-id: uint,
    external-address: (string-ascii 64), ;; Bitcoin/Ethereum address
    external-tx-hash: (optional (string-ascii 66)),
    status: (string-ascii 20), ;; "pending", "confirmed", "settled", "expired"
    created-at: uint, ;; Using STX burn block height as timestamp
    expiry-time: uint,
    fee-amount: uint,
    settled-amount: uint
  }
)

;; Payment Confirmations (from oracles)
(define-map payment-confirmations
  { payment-id: uint, oracle: principal }
  {
    confirmed: bool,
    tx-hash: (string-ascii 66),
    confirmation-time: uint,
    amount-confirmed: uint
  }
)

;; Network Exchange Rates (STX per unit)
(define-map exchange-rates
  { network-id: uint }
  {
    rate: uint, ;; Rate in microSTX per smallest unit of external currency
    last-updated: uint,
    oracle: principal
  }
)

;; Merchant Balances
(define-map merchant-balances
  { merchant: principal }
  { balance: uint }
)

;; Initialize supported networks
(map-set supported-networks 
  { network-id: u1 } 
  { name: "bitcoin", active: true, min-confirmations: u3 }
)

(map-set supported-networks 
  { network-id: u2 } 
  { name: "ethereum", active: true, min-confirmations: u12 }
)

(map-set supported-networks 
  { network-id: u3 } 
  { name: "polygon", active: true, min-confirmations: u20 }
)

(map-set supported-networks 
  { network-id: u4 } 
  { name: "bsc", active: true, min-confirmations: u15 }
)

;; Read-only functions
(define-read-only (get-payment-request (payment-id uint))
  (map-get? payment-requests { payment-id: payment-id })
)

(define-read-only (get-supported-network (network-id uint))
  (map-get? supported-networks { network-id: network-id })
)

(define-read-only (get-exchange-rate (network-id uint))
  (map-get? exchange-rates { network-id: network-id })
)

(define-read-only (get-merchant-balance (merchant principal))
  (default-to u0 (get balance (map-get? merchant-balances { merchant: merchant })))
)

(define-read-only (get-treasury-balance)
  (var-get treasury-balance)
)

(define-read-only (get-payment-counter)
  (var-get payment-counter)
)

(define-read-only (is-oracle-authorized (oracle principal))
  (default-to false (get authorized (map-get? authorized-oracles { oracle: oracle })))
)

(define-read-only (calculate-fee (amount uint))
  (/ (* amount (var-get fee-percentage)) u10000)
)

;; Private functions
(define-private (get-current-time)
  stx-liquid-supply ;; Using liquid supply as a proxy for time/block progression
)

(define-private (is-payment-expired (payment-id uint))
  (match (map-get? payment-requests { payment-id: payment-id })
    payment-data (> (get-current-time) (get expiry-time payment-data))
    true
  )
)

(define-private (update-merchant-balance (merchant principal) (amount uint))
  (let ((current-balance (get-merchant-balance merchant)))
    (map-set merchant-balances 
      { merchant: merchant }
      { balance: (+ current-balance amount) }
    )
  )
)

;; Admin functions
(define-public (set-contract-owner (new-owner principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_NOT_AUTHORIZED)
    (var-set contract-owner new-owner)
    (ok true)
  )
)

(define-public (authorize-oracle (oracle principal) (network-id uint))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_NOT_AUTHORIZED)
    (asserts! (is-some (map-get? supported-networks { network-id: network-id })) ERR_INVALID_NETWORK)
    (map-set authorized-oracles 
      { oracle: oracle }
      { authorized: true, network-id: network-id }
    )
    (ok true)
  )
)

(define-public (revoke-oracle (oracle principal))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_NOT_AUTHORIZED)
    (map-set authorized-oracles 
      { oracle: oracle }
      { authorized: false, network-id: u0 }
    )
    (ok true)
  )
)

(define-public (update-exchange-rate (network-id uint) (rate uint))
  (begin
    (asserts! (is-oracle-authorized tx-sender) ERR_ORACLE_NOT_AUTHORIZED)
    (asserts! (is-some (map-get? supported-networks { network-id: network-id })) ERR_INVALID_NETWORK)
    (map-set exchange-rates
      { network-id: network-id }
      {
        rate: rate,
        last-updated: (get-current-time),
        oracle: tx-sender
      }
    )
    (ok true)
  )
)

(define-public (set-fee-percentage (new-fee uint))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_NOT_AUTHORIZED)
    (asserts! (<= new-fee u1000) ERR_INVALID_AMOUNT) ;; Max 10% fee
    (var-set fee-percentage new-fee)
    (ok true)
  )
)

;; Core payment functions
(define-public (create-payment-request 
  (amount uint) 
  (network-id uint) 
  (external-address (string-ascii 64))
  (expiry-hours uint)
)
  (let (
    (payment-id (+ (var-get payment-counter) u1))
    (current-time (get-current-time))
    (expiry-time (+ current-time (* expiry-hours u3600000000))) ;; Approximate hour calculation
    (fee-amount (calculate-fee amount))
  )
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    (asserts! (is-some (map-get? supported-networks { network-id: network-id })) ERR_INVALID_NETWORK)
    
    (map-set payment-requests
      { payment-id: payment-id }
      {
        merchant: tx-sender,
        amount-requested: amount,
        network-id: network-id,
        external-address: external-address,
        external-tx-hash: none,
        status: "pending",
        created-at: current-time,
        expiry-time: expiry-time,
        fee-amount: fee-amount,
        settled-amount: u0
      }
    )
    
    (var-set payment-counter payment-id)
    (ok payment-id)
  )
)

(define-public (confirm-payment 
  (payment-id uint)
  (tx-hash (string-ascii 66))
  (confirmed-amount uint)
)
  (let (
    (payment-data (unwrap! (map-get? payment-requests { payment-id: payment-id }) ERR_PAYMENT_NOT_FOUND))
    (oracle-data (unwrap! (map-get? authorized-oracles { oracle: tx-sender }) ERR_ORACLE_NOT_AUTHORIZED))
  )
    (asserts! (get authorized oracle-data) ERR_ORACLE_NOT_AUTHORIZED)
    (asserts! (is-eq (get network-id oracle-data) (get network-id payment-data)) ERR_ORACLE_NOT_AUTHORIZED)
    (asserts! (not (is-payment-expired payment-id)) ERR_PAYMENT_EXPIRED)
    (asserts! (is-eq (get status payment-data) "pending") ERR_PAYMENT_ALREADY_SETTLED)
    
    (map-set payment-confirmations
      { payment-id: payment-id, oracle: tx-sender }
      {
        confirmed: true,
        tx-hash: tx-hash,
        confirmation-time: (get-current-time),
        amount-confirmed: confirmed-amount
      }
    )
    
    ;; Update payment status to confirmed
    (map-set payment-requests
      { payment-id: payment-id }
      (merge payment-data { 
        status: "confirmed", 
        external-tx-hash: (some tx-hash)
      })
    )
    
    (ok true)
  )
)

(define-public (settle-payment (payment-id uint))
  (let (
    (payment-data (unwrap! (map-get? payment-requests { payment-id: payment-id }) ERR_PAYMENT_NOT_FOUND))
    (confirmation (map-get? payment-confirmations { payment-id: payment-id, oracle: tx-sender }))
    (merchant (get merchant payment-data))
    (fee-amount (get fee-amount payment-data))
    (gross-amount (get amount-requested payment-data))
    (net-amount (- gross-amount fee-amount))
  )
    (asserts! (is-oracle-authorized tx-sender) ERR_ORACLE_NOT_AUTHORIZED)
    (asserts! (is-eq (get status payment-data) "confirmed") ERR_PAYMENT_NOT_FOUND)
    (asserts! (is-some confirmation) ERR_PAYMENT_NOT_FOUND)
    (asserts! (not (is-payment-expired payment-id)) ERR_PAYMENT_EXPIRED)
    
    ;; Update merchant balance
    (update-merchant-balance merchant net-amount)
    
    ;; Update treasury with fees
    (var-set treasury-balance (+ (var-get treasury-balance) fee-amount))
    
    ;; Update payment status
    (map-set payment-requests
      { payment-id: payment-id }
      (merge payment-data { 
        status: "settled",
        settled-amount: net-amount
      })
    )
    
    (ok net-amount)
  )
)

(define-public (withdraw-merchant-balance (amount uint))
  (let (
    (current-balance (get-merchant-balance tx-sender))
  )
    (asserts! (<= amount current-balance) ERR_INSUFFICIENT_BALANCE)
    (asserts! (> amount u0) ERR_INVALID_AMOUNT)
    
    ;; Update merchant balance
    (map-set merchant-balances
      { merchant: tx-sender }
      { balance: (- current-balance amount) }
    )
    
    ;; Transfer STX to merchant (in a real implementation, this would transfer actual STX)
    ;; For now, we just update the internal accounting
    (ok amount)
  )
)

(define-public (expire-payment (payment-id uint))
  (let (
    (payment-data (unwrap! (map-get? payment-requests { payment-id: payment-id }) ERR_PAYMENT_NOT_FOUND))
  )
    (asserts! (is-payment-expired payment-id) ERR_PAYMENT_NOT_FOUND)
    (asserts! (not (is-eq (get status payment-data) "settled")) ERR_PAYMENT_ALREADY_SETTLED)
    
    (map-set payment-requests
      { payment-id: payment-id }
      (merge payment-data { status: "expired" })
    )
    
    (ok true)
  )
)

;; Emergency functions
(define-public (emergency-withdraw (amount uint))
  (begin
    (asserts! (is-eq tx-sender (var-get contract-owner)) ERR_NOT_AUTHORIZED)
    (asserts! (<= amount (var-get treasury-balance)) ERR_INSUFFICIENT_BALANCE)
    (var-set treasury-balance (- (var-get treasury-balance) amount))
    (ok amount)
  )
)

;; Query functions for payment status
(define-read-only (get-payment-confirmations (payment-id uint) (oracle principal))
  (map-get? payment-confirmations { payment-id: payment-id, oracle: oracle })
)

(define-read-only (is-payment-confirmed (payment-id uint))
  (match (map-get? payment-requests { payment-id: payment-id })
    payment-data (is-eq (get status payment-data) "confirmed")
    false
  )
)

(define-read-only (is-payment-settled (payment-id uint))
  (match (map-get? payment-requests { payment-id: payment-id })
    payment-data (is-eq (get status payment-data) "settled")
    false
  )
)