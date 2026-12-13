; id: utf8ColumnFromOffset
; claim: formal contract and trap-freedom proof for LineIndex.utf8ColumnFromOffset(offset:lineStart:)
; expect: sat unsat unsat unsat unsat
(set-logic QF_BV)
(declare-const |offset| (_ BitVec 64))
(declare-const |lineStart| (_ BitVec 64))

; obligation: utf8ColumnFromOffset_non_vacuity (preconditions of `LineIndex.utf8ColumnFromOffset(offset:lineStart:)` are satisfiable (non-vacuous))
(push)
(assert (and (bvsge |lineStart| (_ bv0 64)) (bvsle |lineStart| (_ bv1000000000 64)) (bvsge |offset| |lineStart|) (bvsle |offset| (_ bv1000000000 64))))
(check-sat)
(pop)

; obligation: utf8ColumnFromOffset_trap-freedom_1 (checked `-` does not overflow)
(push)
(assert (and (and (bvsge |lineStart| (_ bv0 64)) (bvsle |lineStart| (_ bv1000000000 64)) (bvsge |offset| |lineStart|) (bvsle |offset| (_ bv1000000000 64))) (not (= (bvsub ((_ sign_extend 1) |offset|) ((_ sign_extend 1) |lineStart|)) ((_ sign_extend 1) ((_ extract 63 0) (bvsub ((_ sign_extend 1) |offset|) ((_ sign_extend 1) |lineStart|))))))))
(check-sat)
(pop)

; obligation: utf8ColumnFromOffset_trap-freedom_2 (checked `+` does not overflow)
(push)
(assert (and (and (bvsge |lineStart| (_ bv0 64)) (bvsle |lineStart| (_ bv1000000000 64)) (bvsge |offset| |lineStart|) (bvsle |offset| (_ bv1000000000 64))) (not (= (bvadd ((_ sign_extend 1) (bvsub |offset| |lineStart|)) ((_ sign_extend 1) (_ bv1 64))) ((_ sign_extend 1) ((_ extract 63 0) (bvadd ((_ sign_extend 1) (bvsub |offset| |lineStart|)) ((_ sign_extend 1) (_ bv1 64)))))))))
(check-sat)
(pop)

; obligation: utf8ColumnFromOffset_ensures_1 (postcondition `result >= 1` holds on all exit paths)
(push)
(assert (and (and (bvsge |lineStart| (_ bv0 64)) (bvsle |lineStart| (_ bv1000000000 64)) (bvsge |offset| |lineStart|) (bvsle |offset| (_ bv1000000000 64))) (not (bvsge (bvadd (bvsub |offset| |lineStart|) (_ bv1 64)) (_ bv1 64)))))
(check-sat)
(pop)

; obligation: utf8ColumnFromOffset_ensures_2 (postcondition `result == offset - lineStart + 1` holds on all exit paths)
(push)
(assert (and (and (bvsge |lineStart| (_ bv0 64)) (bvsle |lineStart| (_ bv1000000000 64)) (bvsge |offset| |lineStart|) (bvsle |offset| (_ bv1000000000 64))) (not (= (bvadd (bvsub |offset| |lineStart|) (_ bv1 64)) (bvadd (bvsub |offset| |lineStart|) (_ bv1 64))))))
(check-sat)
(pop)
