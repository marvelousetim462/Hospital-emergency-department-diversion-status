;; Diversion Status Coordinator
;; Healthcare capacity platform broadcasting ED closure status, coordinating ambulance routing, and managing patient overflow

;; Constants
(define-constant contract-owner tx-sender)
(define-constant err-owner-only (err u100))
(define-constant err-not-found (err u101))
(define-constant err-already-exists (err u102))
(define-constant err-unauthorized (err u103))
(define-constant err-invalid-status (err u104))
(define-constant err-invalid-capacity (err u105))
(define-constant err-hospital-not-active (err u106))
(define-constant err-invalid-volume (err u107))

;; Diversion status types
(define-constant status-open u0)
(define-constant status-diverted u1)
(define-constant status-critical u2)
(define-constant status-closed u3)

;; Data Variables
(define-data-var hospital-count uint u0)
(define-data-var total-diversions uint u0)
(define-data-var total-patients-diverted uint u0)

;; Data Maps

;; Hospital registration and details
(define-map hospitals
  { hospital-id: uint }
  {
    name: (string-ascii 100),
    admin: principal,
    location: (string-ascii 100),
    max-capacity: uint,
    current-capacity: uint,
    status: uint,
    total-patients: uint,
    total-diverted: uint,
    is-active: bool,
    registered-at: uint
  }
)

;; Hospital lookup by admin
(define-map hospital-admins
  { admin: principal }
  { hospital-id: uint }
)

;; Diversion events history
(define-map diversion-events
  { hospital-id: uint, event-id: uint }
  {
    status: uint,
    reason: (string-ascii 200),
    timestamp: uint,
    capacity-at-change: uint,
    expected-duration: uint,
    affected-services: (string-ascii 100)
  }
)

;; Event counter per hospital
(define-map hospital-event-count
  { hospital-id: uint }
  { count: uint }
)

;; Patient volume tracking
(define-map patient-volumes
  { hospital-id: uint, period: uint }
  {
    incoming-count: uint,
    diverted-count: uint,
    accepted-count: uint,
    wait-time-avg: uint,
    critical-cases: uint
  }
)

;; Regional coordinator access
(define-map regional-coordinators
  { coordinator: principal }
  { is-authorized: bool, region: (string-ascii 50) }
)

;; EMS service authorization
(define-map ems-services
  { service-id: uint }
  {
    name: (string-ascii 100),
    contact: principal,
    region: (string-ascii 50),
    is-active: bool
  }
)

(define-data-var ems-count uint u0)

;; Public Functions

;; Register a new hospital facility
(define-public (register-hospital (name (string-ascii 100)) (location (string-ascii 100)) (max-capacity uint))
  (let
    (
      (new-hospital-id (+ (var-get hospital-count) u1))
    )
    (asserts! (> max-capacity u0) err-invalid-capacity)
    (asserts! (is-none (map-get? hospital-admins { admin: tx-sender })) err-already-exists)
    
    (map-set hospitals
      { hospital-id: new-hospital-id }
      {
        name: name,
        admin: tx-sender,
        location: location,
        max-capacity: max-capacity,
        current-capacity: u0,
        status: status-open,
        total-patients: u0,
        total-diverted: u0,
        is-active: true,
        registered-at: burn-block-height
      }
    )
    
    (map-set hospital-admins
      { admin: tx-sender }
      { hospital-id: new-hospital-id }
    )
    
    (map-set hospital-event-count
      { hospital-id: new-hospital-id }
      { count: u0 }
    )
    
    (var-set hospital-count new-hospital-id)
    (ok new-hospital-id)
  )
)

;; Update hospital diversion status
(define-public (update-diversion-status 
  (hospital-id uint) 
  (new-status uint) 
  (reason (string-ascii 200))
  (expected-duration uint)
  (affected-services (string-ascii 100)))
  (let
    (
      (hospital (unwrap! (map-get? hospitals { hospital-id: hospital-id }) err-not-found))
      (event-count (default-to { count: u0 } (map-get? hospital-event-count { hospital-id: hospital-id })))
      (new-event-id (+ (get count event-count) u1))
    )
    (asserts! (is-eq (get admin hospital) tx-sender) err-unauthorized)
    (asserts! (get is-active hospital) err-hospital-not-active)
    (asserts! (<= new-status status-closed) err-invalid-status)
    
    ;; Update hospital status
    (map-set hospitals
      { hospital-id: hospital-id }
      (merge hospital { 
        status: new-status,
        total-diverted: (if (is-eq new-status status-diverted) 
                          (+ (get total-diverted hospital) u1)
                          (get total-diverted hospital))
      })
    )
    
    ;; Record diversion event
    (map-set diversion-events
      { hospital-id: hospital-id, event-id: new-event-id }
      {
        status: new-status,
        reason: reason,
        timestamp: burn-block-height,
        capacity-at-change: (get current-capacity hospital),
        expected-duration: expected-duration,
        affected-services: affected-services
      }
    )
    
    ;; Update event count
    (map-set hospital-event-count
      { hospital-id: hospital-id }
      { count: new-event-id }
    )
    
    ;; Update global stats if diverted
    (if (is-eq new-status status-diverted)
      (var-set total-diversions (+ (var-get total-diversions) u1))
      true
    )
    
    (ok true)
  )
)

;; Update current capacity
(define-public (update-capacity (hospital-id uint) (current-capacity uint))
  (let
    (
      (hospital (unwrap! (map-get? hospitals { hospital-id: hospital-id }) err-not-found))
    )
    (asserts! (is-eq (get admin hospital) tx-sender) err-unauthorized)
    (asserts! (get is-active hospital) err-hospital-not-active)
    (asserts! (<= current-capacity (get max-capacity hospital)) err-invalid-capacity)
    
    (map-set hospitals
      { hospital-id: hospital-id }
      (merge hospital { current-capacity: current-capacity })
    )
    
    (ok true)
  )
)

;; Record patient volume for a period
(define-public (record-patient-volume 
  (hospital-id uint)
  (period uint)
  (incoming uint)
  (diverted uint)
  (accepted uint)
  (wait-time uint)
  (critical uint))
  (let
    (
      (hospital (unwrap! (map-get? hospitals { hospital-id: hospital-id }) err-not-found))
    )
    (asserts! (is-eq (get admin hospital) tx-sender) err-unauthorized)
    (asserts! (get is-active hospital) err-hospital-not-active)
    (asserts! (is-eq incoming (+ diverted accepted)) err-invalid-volume)
    
    (map-set patient-volumes
      { hospital-id: hospital-id, period: period }
      {
        incoming-count: incoming,
        diverted-count: diverted,
        accepted-count: accepted,
        wait-time-avg: wait-time,
        critical-cases: critical
      }
    )
    
    ;; Update hospital totals
    (map-set hospitals
      { hospital-id: hospital-id }
      (merge hospital { 
        total-patients: (+ (get total-patients hospital) accepted)
      })
    )
    
    ;; Update global diverted count
    (var-set total-patients-diverted (+ (var-get total-patients-diverted) diverted))
    
    (ok true)
  )
)

;; Register EMS service
(define-public (register-ems-service (name (string-ascii 100)) (region (string-ascii 50)))
  (let
    (
      (new-ems-id (+ (var-get ems-count) u1))
    )
    (map-set ems-services
      { service-id: new-ems-id }
      {
        name: name,
        contact: tx-sender,
        region: region,
        is-active: true
      }
    )
    
    (var-set ems-count new-ems-id)
    (ok new-ems-id)
  )
)

;; Authorize regional coordinator
(define-public (authorize-coordinator (coordinator principal) (region (string-ascii 50)))
  (begin
    (asserts! (is-eq tx-sender contract-owner) err-owner-only)
    
    (map-set regional-coordinators
      { coordinator: coordinator }
      { is-authorized: true, region: region }
    )
    
    (ok true)
  )
)

;; Deactivate hospital
(define-public (deactivate-hospital (hospital-id uint))
  (let
    (
      (hospital (unwrap! (map-get? hospitals { hospital-id: hospital-id }) err-not-found))
    )
    (asserts! (is-eq (get admin hospital) tx-sender) err-unauthorized)
    
    (map-set hospitals
      { hospital-id: hospital-id }
      (merge hospital { is-active: false })
    )
    
    (ok true)
  )
)

;; Read-only functions

;; Get hospital details
(define-read-only (get-hospital-info (hospital-id uint))
  (ok (unwrap! (map-get? hospitals { hospital-id: hospital-id }) err-not-found))
)

;; Get current diversion status
(define-read-only (get-diversion-status (hospital-id uint))
  (ok (get status (unwrap! (map-get? hospitals { hospital-id: hospital-id }) err-not-found)))
)

;; Get hospital capacity info
(define-read-only (get-capacity-info (hospital-id uint))
  (let
    (
      (hospital (unwrap! (map-get? hospitals { hospital-id: hospital-id }) err-not-found))
    )
    (ok {
      current: (get current-capacity hospital),
      max: (get max-capacity hospital),
      available: (- (get max-capacity hospital) (get current-capacity hospital)),
      utilization: (/ (* (get current-capacity hospital) u100) (get max-capacity hospital))
    })
  )
)

;; Get diversion event details
(define-read-only (get-diversion-event (hospital-id uint) (event-id uint))
  (ok (unwrap! (map-get? diversion-events { hospital-id: hospital-id, event-id: event-id }) err-not-found))
)

;; Get patient volume for period
(define-read-only (get-patient-volume (hospital-id uint) (period uint))
  (ok (unwrap! (map-get? patient-volumes { hospital-id: hospital-id, period: period }) err-not-found))
)

;; Get hospital by admin
(define-read-only (get-hospital-by-admin (admin principal))
  (ok (unwrap! (map-get? hospital-admins { admin: admin }) err-not-found))
)

;; Check if coordinator is authorized
(define-read-only (is-coordinator-authorized (coordinator principal))
  (ok (default-to false (get is-authorized (map-get? regional-coordinators { coordinator: coordinator }))))
)

;; Get EMS service info
(define-read-only (get-ems-service (service-id uint))
  (ok (unwrap! (map-get? ems-services { service-id: service-id }) err-not-found))
)

;; Get total hospital count
(define-read-only (get-hospital-count)
  (ok (var-get hospital-count))
)

;; Get total diversions
(define-read-only (get-total-diversions)
  (ok (var-get total-diversions))
)

;; Get total patients diverted
(define-read-only (get-total-patients-diverted)
  (ok (var-get total-patients-diverted))
)

;; Get hospital event count
(define-read-only (get-hospital-event-count (hospital-id uint))
  (ok (get count (default-to { count: u0 } (map-get? hospital-event-count { hospital-id: hospital-id }))))
)

;; Check if hospital is accepting patients
(define-read-only (is-accepting-patients (hospital-id uint))
  (let
    (
      (hospital (unwrap! (map-get? hospitals { hospital-id: hospital-id }) err-not-found))
    )
    (ok (and 
      (get is-active hospital)
      (is-eq (get status hospital) status-open)
      (< (get current-capacity hospital) (get max-capacity hospital))
    ))
  )
)

;; Get regional capacity summary (simplified version for single hospital)
(define-read-only (get-hospital-stats (hospital-id uint))
  (let
    (
      (hospital (unwrap! (map-get? hospitals { hospital-id: hospital-id }) err-not-found))
    )
    (ok {
      total-patients: (get total-patients hospital),
      total-diverted: (get total-diverted hospital),
      current-status: (get status hospital),
      is-active: (get is-active hospital)
    })
  )
)

