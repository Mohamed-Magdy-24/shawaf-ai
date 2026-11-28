# تشغيل التدريب على سيرفر GPU (خطوة بخطوة)

كل خطوة أمر واحد. الجهاز المطلوب: Linux فيه Python 3.10 أو أحدث، كارت NVIDIA وعليه تعريف CUDA، ومساحة 30 جيجا فاضية.
الكود كله بترخيص Apache-2.0 (YOLOX). مفيش Ultralytics لأنه AGPL.

## 1. تجهيز البيئة

```bash
git clone https://github.com/Mohamed-Magdy-24/shawaf-ai && cd shawaf-ai/training
python3 -m venv .venv && . .venv/bin/activate
pip install -r requirements.txt
pip install --no-deps yolox==0.3.0
```

## 2. مكان الداتا والنتايج

```bash
export DATA_ROOT=$HOME/shawaf-data WORK_DIR=$HOME/shawaf-work PYTHONPATH=.
```

## 3. تحميل الداتا العامة (بتتأكد من الـ hash)

```bash
python -m shawaf_train.fetch_data
```

## 4. داتا محتاجة تحميل يدوي (اختياري، بتحسّن الـ hair net والـ mask)

- IEEE DataPort (hair net وmask وgloves من مصنع حقيقي): محتاج حساب IEEE مجاني. حمّل الملف وفكّه في `$DATA_ROOT/ieee_cheese_ppe`.
- Humans in the Loop (medical mask): من الفورم في صفحتهم. فكّه في `$DATA_ROOT/hitl_medical_mask`.
- بعد التحميل افتح `configs/factory_v1.yaml` واملا `class_map` للمصدر بأسماء الكلاسات اللي في `dataset.yaml` بتاعه. مثال: `{hairnet: head_cover, no_hairnet: no_head_cover, mask: face_mask, no_mask: no_face_mask}`.

## 5. تجهيز الداتا (دمج كل المصادر وتقسيم train / val / test)

```bash
python -m shawaf_train.prepare --config configs/factory_v1.yaml
```

بيطلع `manifest.json` فيه عدد الصور لكل مصدر وعدد الـ boxes لكل كلاس. أي مصدر مش موجود بيتكتب `missing`.

## 6. التدريب

```bash
python -m shawaf_train.train --config configs/factory_v1.yaml
```

لو وقف في النص كمّل من آخر epoch:

```bash
python -m shawaf_train.train --config configs/factory_v1.yaml --resume
```

لو الكارت صغير قلّل `batch_size` في الملف. لو عايز صور أكتر من كل مصدر زوّد `max_images_per_source`.

## 7. تصدير ONNX

```bash
python -m shawaf_train.export --config configs/factory_v1.yaml
```

## 8. القياس على صور مش اتدرب عليها

```bash
python -m shawaf_train.evaluate --config configs/factory_v1.yaml
```

بيكتب `eval_report.md` فيه AP وprecision وrecall لكل كلاس وسرعة CPU على core واحد. وبيكتب حالة كل كلاس (`good` أو `weak` أو `not_trained`) جوه `model.json`. الـ worker مش بيشغّل أي قاعدة كلاساتها مش `good` أو `weak`.

## 9. التركيب على الـ worker

```bash
mkdir -p models/factory && cp $WORK_DIR/export/factory_v1/model.onnx $WORK_DIR/export/factory_v1/model.json models/factory/
```

المجلد `models` هو `SHAWAF_MODELS_DIR`. اعمل restart للـ worker. من شاشة قواعد السلامة هتلاقي القواعد اللي الموديل يقدر يشغّلها.

## 10. تحسين الموديل بصور الكاميرات بتاعتك

```bash
python -m shawaf_train.footage --config configs/factory_v1.yaml --video clip.mp4 --out $DATA_ROOT/own_footage/inbox --prelabel
```

- بيقص صورة كل ثانيتين (قابل للتغيير) ويتجاهل الصور المتكررة، وبيكتب boxes مبدئية من الموديل الحالي.
- افتح الفولدر في CVAT أو Label Studio (مجانيين)، صحّح الـ boxes، واعمل export بصيغة YOLO.
- حط الناتج في `$DATA_ROOT/own_footage/train` و`val` و`test` مع ملف `classes.txt`، وكرر الخطوات 5 و6 و7 و8.
- الصور بتفضل على جهازك ومش بتتبعت لأي مكان.
- لو الفيديو من RTSP حط العنوان في متغير بيئة واستخدم `--video-env NAME` بدل `--video` عشان الباسورد ما يظهرش.

## ملاحظات أمانة

- الأرقام اللي في التقرير على داتا عامة، مش على كاميرات المصنع. الأرقام الحقيقية بتطلع بعد تصوير ولصق labels من كاميراتك.
- قواعد السجاير والكمامة والـ hair net إشارات مراجعة للإنسان، مش اتهام تلقائي.
