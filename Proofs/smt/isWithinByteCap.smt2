; id: isWithinByteCap
; claim: formal contract and trap-freedom proof for BoundedFileReader.isWithinByteCap(size:cap:)
; expect: sat unsat
(set-logic QF_BV)
(declare-const |size| (_ BitVec 64))
(declare-const |cap| (_ BitVec 64))

; obligation: isWithinByteCap_non_vacuity (preconditions of `BoundedFileReader.isWithinByteCap(size:cap:)` are satisfiable (non-vacuous))
(push)
(assert (bvsge |cap| (_ bv0 64)))
(check-sat)
(pop)

; obligation: isWithinByteCap_ensures_1 (postcondition `implies(result, size >= 0 && size <= cap)` holds on all exit paths)
(push)
(assert (and (bvsge |cap| (_ bv0 64)) (not (=> (and (bvsge |size| (_ bv0 64)) (bvsle |size| |cap|)) (and (bvsge |size| (_ bv0 64)) (bvsle |size| |cap|))))))
(check-sat)
(pop)
