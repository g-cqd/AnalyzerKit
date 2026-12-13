; id: clampedUTF8ByteOffset
; claim: formal contract and trap-freedom proof for LineIndex.clampedUTF8ByteOffset(start:endOffset:utf8Column:)
; expect: sat unsat unsat unsat unsat unsat
(set-logic QF_BV)
(declare-const |start| (_ BitVec 64))
(declare-const |endOffset| (_ BitVec 64))
(declare-const |utf8Column| (_ BitVec 64))

; obligation: clampedUTF8ByteOffset_non_vacuity (preconditions of `LineIndex.clampedUTF8ByteOffset(start:endOffset:utf8Column:)` are satisfiable (non-vacuous))
(push)
(assert (and (bvsge |start| (_ bv0 64)) (bvsle |start| (_ bv1000000000 64)) (bvsge |endOffset| |start|) (bvsle |endOffset| (_ bv1000000000 64)) (bvsge |utf8Column| (bvneg (_ bv1000000 64))) (bvsle |utf8Column| (_ bv1000000000 64))))
(check-sat)
(pop)

; obligation: clampedUTF8ByteOffset_trap-freedom_1 (checked `-` does not overflow)
(push)
(assert (and (and (and (bvsge |start| (_ bv0 64)) (bvsle |start| (_ bv1000000000 64)) (bvsge |endOffset| |start|) (bvsle |endOffset| (_ bv1000000000 64)) (bvsge |utf8Column| (bvneg (_ bv1000000 64))) (bvsle |utf8Column| (_ bv1000000000 64))) (bvsgt |utf8Column| (_ bv1 64))) (not (= (bvsub ((_ sign_extend 1) |utf8Column|) ((_ sign_extend 1) (_ bv1 64))) ((_ sign_extend 1) ((_ extract 63 0) (bvsub ((_ sign_extend 1) |utf8Column|) ((_ sign_extend 1) (_ bv1 64)))))))))
(check-sat)
(pop)

; obligation: clampedUTF8ByteOffset_trap-freedom_2 (checked `-` does not overflow)
(push)
(assert (and (and (bvsge |start| (_ bv0 64)) (bvsle |start| (_ bv1000000000 64)) (bvsge |endOffset| |start|) (bvsle |endOffset| (_ bv1000000000 64)) (bvsge |utf8Column| (bvneg (_ bv1000000 64))) (bvsle |utf8Column| (_ bv1000000000 64))) (not (= (bvsub ((_ sign_extend 1) |endOffset|) ((_ sign_extend 1) |start|)) ((_ sign_extend 1) ((_ extract 63 0) (bvsub ((_ sign_extend 1) |endOffset|) ((_ sign_extend 1) |start|))))))))
(check-sat)
(pop)

; obligation: clampedUTF8ByteOffset_trap-freedom_3 (checked `+` does not overflow)
(push)
(assert (and (and (bvsge |start| (_ bv0 64)) (bvsle |start| (_ bv1000000000 64)) (bvsge |endOffset| |start|) (bvsle |endOffset| (_ bv1000000000 64)) (bvsge |utf8Column| (bvneg (_ bv1000000 64))) (bvsle |utf8Column| (_ bv1000000000 64))) (not (= (bvadd ((_ sign_extend 1) |start|) ((_ sign_extend 1) (ite (bvslt (ite (bvsgt |utf8Column| (_ bv1 64)) (bvsub |utf8Column| (_ bv1 64)) (_ bv0 64)) (bvsub |endOffset| |start|)) (ite (bvsgt |utf8Column| (_ bv1 64)) (bvsub |utf8Column| (_ bv1 64)) (_ bv0 64)) (bvsub |endOffset| |start|)))) ((_ sign_extend 1) ((_ extract 63 0) (bvadd ((_ sign_extend 1) |start|) ((_ sign_extend 1) (ite (bvslt (ite (bvsgt |utf8Column| (_ bv1 64)) (bvsub |utf8Column| (_ bv1 64)) (_ bv0 64)) (bvsub |endOffset| |start|)) (ite (bvsgt |utf8Column| (_ bv1 64)) (bvsub |utf8Column| (_ bv1 64)) (_ bv0 64)) (bvsub |endOffset| |start|))))))))))
(check-sat)
(pop)

; obligation: clampedUTF8ByteOffset_ensures_1 (postcondition `result >= start` holds on all exit paths)
(push)
(assert (and (and (bvsge |start| (_ bv0 64)) (bvsle |start| (_ bv1000000000 64)) (bvsge |endOffset| |start|) (bvsle |endOffset| (_ bv1000000000 64)) (bvsge |utf8Column| (bvneg (_ bv1000000 64))) (bvsle |utf8Column| (_ bv1000000000 64))) (not (bvsge (bvadd |start| (ite (bvslt (ite (bvsgt |utf8Column| (_ bv1 64)) (bvsub |utf8Column| (_ bv1 64)) (_ bv0 64)) (bvsub |endOffset| |start|)) (ite (bvsgt |utf8Column| (_ bv1 64)) (bvsub |utf8Column| (_ bv1 64)) (_ bv0 64)) (bvsub |endOffset| |start|))) |start|))))
(check-sat)
(pop)

; obligation: clampedUTF8ByteOffset_ensures_2 (postcondition `result <= endOffset` holds on all exit paths)
(push)
(assert (and (and (bvsge |start| (_ bv0 64)) (bvsle |start| (_ bv1000000000 64)) (bvsge |endOffset| |start|) (bvsle |endOffset| (_ bv1000000000 64)) (bvsge |utf8Column| (bvneg (_ bv1000000 64))) (bvsle |utf8Column| (_ bv1000000000 64))) (not (bvsle (bvadd |start| (ite (bvslt (ite (bvsgt |utf8Column| (_ bv1 64)) (bvsub |utf8Column| (_ bv1 64)) (_ bv0 64)) (bvsub |endOffset| |start|)) (ite (bvsgt |utf8Column| (_ bv1 64)) (bvsub |utf8Column| (_ bv1 64)) (_ bv0 64)) (bvsub |endOffset| |start|))) |endOffset|))))
(check-sat)
(pop)
