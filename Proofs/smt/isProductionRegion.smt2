; id: isProductionRegion
; claim: formal contract and trap-freedom proof for CodeRegion.isProductionRegion(_:)
; expect: unsat unsat
(set-logic QF_BV)
(declare-const |rawValue| (_ BitVec 8))

; obligation: isProductionRegion_ensures_1 (postcondition `implies(result, rawValue == 0)` holds on all exit paths)
(push)
(assert (and true (not (=> (= |rawValue| (_ bv0 8)) (= |rawValue| (_ bv0 8))))))
(check-sat)
(pop)

; obligation: isProductionRegion_ensures_2 (postcondition `implies(rawValue != 0, !result)` holds on all exit paths)
(push)
(assert (and true (not (=> (not (= |rawValue| (_ bv0 8))) (not (= |rawValue| (_ bv0 8)))))))
(check-sat)
(pop)
