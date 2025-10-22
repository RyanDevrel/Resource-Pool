;; Resource Pool - Decentralized Resource Allocation Contract
;; Manages shared resource pools with allocation limits and priority-based distribution

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-insufficient-resources (err u102))
(define-constant err-invalid-amount (err u103))
(define-constant err-unauthorized (err u104))
(define-constant err-pool-inactive (err u105))
(define-constant err-allocation-exceeded (err u106))
(define-constant err-already-exists (err u107))

;; Data Variables
(define-data-var pool-counter uint u0)
(define-data-var total-allocations uint u0)
(define-data-var system-paused bool false)

;; Data Maps
(define-map resource-pools
    uint
    {
        name: (string-ascii 64),
        manager: principal,
        total-capacity: uint,
        allocated: uint,
        available: uint,
        created-at: uint,
        is-active: bool,
        min-allocation: uint,
        max-allocation: uint
    }
)

(define-map user-allocations
    {pool-id: uint, user: principal}
    {
        amount: uint,
        allocated-at: uint,
        priority: uint,
        is-active: bool,
        last-updated: uint
    }
)

(define-map pool-contributors
    {pool-id: uint, contributor: principal}
    uint
)

(define-map user-pools
    principal
    (list 50 uint)
)

(define-map allocation-history
    uint
    {
        pool-id: uint,
        user: principal,
        amount: uint,
        action: (string-ascii 16),
        timestamp: uint
    }
)

;; Read-Only Functions
(define-read-only (get-pool-info (pool-id uint))
    (map-get? resource-pools pool-id)
)

(define-read-only (get-user-allocation (pool-id uint) (user principal))
    (map-get? user-allocations {pool-id: pool-id, user: user})
)

(define-read-only (get-pool-contribution (pool-id uint) (contributor principal))
    (default-to u0 (map-get? pool-contributors {pool-id: pool-id, contributor: contributor}))
)

(define-read-only (get-user-pools (user principal))
    (default-to (list) (map-get? user-pools user))
)

(define-read-only (get-allocation-record (record-id uint))
    (map-get? allocation-history record-id)
)

(define-read-only (get-total-pools)
    (var-get pool-counter)
)

(define-read-only (get-total-allocations)
    (var-get total-allocations)
)

;; Private Functions
(define-private (add-to-user-pools (user principal) (pool-id uint))
    (let ((current-list (default-to (list) (map-get? user-pools user))))
        (map-set user-pools user 
            (unwrap-panic (as-max-len? (append current-list pool-id) u50))
        )
    )
)

(define-private (record-allocation-event 
    (pool-id uint) 
    (user principal) 
    (amount uint) 
    (action (string-ascii 16))
)
    (let ((record-id (+ (var-get total-allocations) u1)))
        (map-set allocation-history record-id {
            pool-id: pool-id,
            user: user,
            amount: amount,
            action: action,
            timestamp: stacks-block-height
        })
        (var-set total-allocations record-id)
    )
)

;; Public Functions
(define-public (create-pool
    (name (string-ascii 64))
    (total-capacity uint)
    (min-allocation uint)
    (max-allocation uint)
)
    (let ((pool-id (+ (var-get pool-counter) u1)))
        (asserts! (not (var-get system-paused)) err-unauthorized)
        (asserts! (> total-capacity u0) err-invalid-amount)
        (asserts! (<= min-allocation max-allocation) err-invalid-amount)
        (asserts! (<= max-allocation total-capacity) err-invalid-amount)
        
        (map-set resource-pools pool-id {
            name: name,
            manager: tx-sender,
            total-capacity: total-capacity,
            allocated: u0,
            available: total-capacity,
            created-at: stacks-block-height,
            is-active: true,
            min-allocation: min-allocation,
            max-allocation: max-allocation
        })
        
        (var-set pool-counter pool-id)
        (ok pool-id)
    )
)

(define-public (contribute-to-pool (pool-id uint) (amount uint))
    (let ((pool (unwrap! (get-pool-info pool-id) err-not-found)))
        (asserts! (get is-active pool) err-pool-inactive)
        (asserts! (> amount u0) err-invalid-amount)
        
        (let ((current-contribution (get-pool-contribution pool-id tx-sender)))
            (map-set pool-contributors 
                {pool-id: pool-id, contributor: tx-sender}
                (+ current-contribution amount)
            )
        )
        
        (map-set resource-pools pool-id
            (merge pool {
                total-capacity: (+ (get total-capacity pool) amount),
                available: (+ (get available pool) amount)
            })
        )
        
        (ok true)
    )
)

(define-public (allocate-resource
    (pool-id uint)
    (amount uint)
    (priority uint)
)
    (let (
        (pool (unwrap! (get-pool-info pool-id) err-not-found))
        (existing-allocation (map-get? user-allocations {pool-id: pool-id, user: tx-sender}))
    )
        (asserts! (get is-active pool) err-pool-inactive)
        (asserts! (>= amount (get min-allocation pool)) err-invalid-amount)
        (asserts! (<= amount (get max-allocation pool)) err-allocation-exceeded)
        (asserts! (>= (get available pool) amount) err-insufficient-resources)
        (asserts! (is-none existing-allocation) err-already-exists)
        
        (map-set user-allocations 
            {pool-id: pool-id, user: tx-sender}
            {
                amount: amount,
                allocated-at: stacks-block-height,
                priority: priority,
                is-active: true,
                last-updated: stacks-block-height
            }
        )
        
        (map-set resource-pools pool-id
            (merge pool {
                allocated: (+ (get allocated pool) amount),
                available: (- (get available pool) amount)
            })
        )
        
        (add-to-user-pools tx-sender pool-id)
        (record-allocation-event pool-id tx-sender amount "allocate")
        
        (ok true)
    )
)

(define-public (release-resource (pool-id uint))
    (let (
        (pool (unwrap! (get-pool-info pool-id) err-not-found))
        (allocation (unwrap! (get-user-allocation pool-id tx-sender) err-not-found))
    )
        (asserts! (get is-active allocation) err-unauthorized)
        
        (map-set user-allocations 
            {pool-id: pool-id, user: tx-sender}
            (merge allocation {is-active: false, last-updated: stacks-block-height})
        )
        
        (map-set resource-pools pool-id
            (merge pool {
                allocated: (- (get allocated pool) (get amount allocation)),
                available: (+ (get available pool) (get amount allocation))
            })
        )
        
        (record-allocation-event pool-id tx-sender (get amount allocation) "release")
        
        (ok true)
    )
)

(define-public (update-allocation
    (pool-id uint)
    (new-amount uint)
)
    (let (
        (pool (unwrap! (get-pool-info pool-id) err-not-found))
        (allocation (unwrap! (get-user-allocation pool-id tx-sender) err-not-found))
        (amount-diff (if (> new-amount (get amount allocation))
            (- new-amount (get amount allocation))
            (- (get amount allocation) new-amount)
        ))
    )
        (asserts! (get is-active pool) err-pool-inactive)
        (asserts! (get is-active allocation) err-unauthorized)
        (asserts! (>= new-amount (get min-allocation pool)) err-invalid-amount)
        (asserts! (<= new-amount (get max-allocation pool)) err-allocation-exceeded)
        
        (if (> new-amount (get amount allocation))
            (asserts! (>= (get available pool) amount-diff) err-insufficient-resources)
            true
        )
        
        (map-set user-allocations 
            {pool-id: pool-id, user: tx-sender}
            (merge allocation {
                amount: new-amount,
                last-updated: stacks-block-height
            })
        )
        
        (map-set resource-pools pool-id
            (merge pool {
                allocated: (if (> new-amount (get amount allocation))
                    (+ (get allocated pool) amount-diff)
                    (- (get allocated pool) amount-diff)
                ),
                available: (if (> new-amount (get amount allocation))
                    (- (get available pool) amount-diff)
                    (+ (get available pool) amount-diff)
                )
            })
        )
        
        (record-allocation-event pool-id tx-sender new-amount "update")
        
        (ok true)
    )
)

(define-public (toggle-pool-status (pool-id uint))
    (let ((pool (unwrap! (get-pool-info pool-id) err-not-found)))
        (asserts! (is-eq tx-sender (get manager pool)) err-unauthorized)
        
        (map-set resource-pools pool-id
            (merge pool {is-active: (not (get is-active pool))})
        )
        
        (ok true)
    )
)

(define-public (toggle-system-pause)
    (begin
        (asserts! (is-eq tx-sender contract-owner) err-owner-only)
        (var-set system-paused (not (var-get system-paused)))
        (ok true)
    )
)
