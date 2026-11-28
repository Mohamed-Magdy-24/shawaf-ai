# Evaluation of factory_v1_cpu

Held-out test images: 625. Operating point: score >= 0.25, IoU >= 0.5.

| class | train boxes | test boxes | AP50 | AP50-95 | precision | recall | status |
|---|---:|---:|---:|---:|---:|---:|---|
| person | 3355 | 95 | 0.818 | 0.461 | 0.699 | 0.832 | good |
| helmet | 7061 | 596 | 0.838 | 0.459 | 0.789 | 0.815 | good |
| no_helmet | 1924 | 144 | 0.756 | 0.397 | 0.604 | 0.806 | good |
| head_cover | 0 | 0 | - | - | - | - | not_trained |
| no_head_cover | 0 | 0 | - | - | - | - | not_trained |
| face_mask | 0 | 0 | - | - | - | - | not_trained |
| no_face_mask | 0 | 0 | - | - | - | - | not_trained |
| vest | 1388 | 29 | 0.768 | 0.402 | 0.634 | 0.897 | not_enough_test_data |
| no_vest | 1124 | 30 | 0.719 | 0.379 | 0.526 | 0.667 | good |
| cigarette | 446 | 111 | 0.684 | 0.229 | 0.619 | 0.703 | good |
| smoke | 1091 | 309 | 0.521 | 0.272 | 0.650 | 0.498 | weak |
| fire | 1373 | 382 | 0.462 | 0.190 | 0.481 | 0.510 | weak |

CPU speed, 1 thread(s), whole frame including resize and NMS: median 24.6 ms, p95 25.6 ms over 50 runs.
