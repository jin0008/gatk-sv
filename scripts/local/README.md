# 로컬 PC에서 GATK-SV joint calling 실행하기

클라우드(Terra) 없이 리눅스 PC 한 대에서 GATK-SV를 단계별로 실행하는 스크립트입니다.
각 스크립트는 기존 WDL 모듈을 [miniwdl](https://miniwdl.readthedocs.io)과 docker로 그대로 실행합니다.
WDL은 여섯 곳만 고쳤습니다. `CallGenomicDisorderCNVs.wdl`은 스레드 수를 제한해 몇 시간 걸리던 작업을 몇 분으로 줄였습니다. `CombineBatches.wdl`은 `BOTHSIDES_SUPPORT` 표시가 모두 지워지던 원본 오류를 고쳤습니다. `FilterBatchSamples.wdl`에는 뺄 샘플을 이름으로 지정하는 입력을 더했습니다. `CollectCoverage.wdl`과 `GermlineCNVTasks.wdl`은 miniwdl이 읽지 못하는 표기만 바꿨습니다. `Scramble.wdl`은 poly-G 잡음 read가 한 위치에 수십만 개 쌓이면 Scramble이 멈추는 문제 때문에 고쳤습니다. 나머지 계산 방법은 그대로입니다. 00~13 모두 실제 WGS 87~107명으로 끝까지 돌렸습니다.

## 준비물

- 리눅스, docker(sudo 없이 실행 가능), `jq`, `curl`, `python3-venv`, `openssl`
- hg38에 정렬된 30x 정도의 WGS BAM 또는 CRAM과 인덱스
- `WORK_DIR`용 빠른 디스크. CRAM은 Wham 단계에서 샘플마다 CRAM의 약 3.5배인 임시 BAM을 만듭니다.
  `WORK_DIR`는 하드링크를 지원하는 파일시스템(ext4, xfs 등)이어야 합니다. exFAT은 쓸 수 없습니다.

폴더 구조는 `<드라이브>/.../<샘플>/<샘플>.dedup.bam` 또는 `.dedup.cram`입니다.
원본은 읽기만 하며, 복사하지 않고 링크로 연결합니다. `.g.vcf.gz`는 쓰지 않습니다.
B-allele frequency는 02 단계가 BAM/CRAM의 dbSNP 위치에서 직접 셉니다.

## 실행

```bash
cd scripts/local
cp config.example.sh config.sh       # 경로를 수정하세요

bash gatksv.sh                       # 진행 상황과 다음에 실행할 명령
bash gatksv.sh 00                    # 한 단계만 실행
bash gatksv.sh 04-08                 # 여러 단계를 차례로 실행, 오류가 나면 멈춤
bash gatksv.sh --bg 04-08            # 터미널을 닫아도 계속 실행
bash gatksv.sh log                   # 가장 최근 로그 따라 보기
```

직접 확인이 필요한 `03`과 `08` 뒤에서는 범위로 실행해도 멈춥니다. 로그는 `WORK_DIR/logs/`에 남습니다.
단계별 스크립트를 직접 실행해도 결과는 같습니다. 각 단계가 하는 일은 다음과 같습니다.

```bash
bash 00_setup.sh                     # 리소스 약 23GB와 docker 이미지 다운로드, 동작 시험
bash 01_manifest.sh                  # 샘플 찾기와 검사
bash 02_sample_evidence.sh --limit 1 # 먼저 1명으로 시간과 디스크 사용량 확인
bash 02_sample_evidence.sh           # 나머지 전체 (끝난 샘플은 건너뜀)
bash 02_sample_evidence.sh --status  # 진행 상황

bash 03_evidence_qc.sh               # 샘플 QC, 검토용 표와 PED 초안
# 여기서 qc/ 폴더의 두 파일을 직접 확인합니다 (아래 설명)

bash 04_train_gcnv.sh                # 샘플과 batch 확정, gCNV 모델 학습
bash 05_gather_batch_evidence.sh     # batch별 증거 병합, depth 기반 CNV
bash 06_cluster_batch.sh             # caller별 SV 묶기
bash 07_batch_metrics.sh             # 후보 SV의 근거 검정
bash 08_filter_sites.sh              # 약한 후보 제거, 샘플별 SV 개수 그림
# 그림을 보고 이상 샘플을 얼마나 뺄지 정합니다
bash 09_filter_samples.sh            # 기본값은 샘플을 빼지 않음. 6 IQR 기준이면 뒤에 6, 특정 샘플도 빼려면 그 뒤에 이름
bash 10_genotype.sh                  # 전체 후보를 모든 샘플에서 genotyping
bash 11_make_cohort_vcf.sh           # batch 합치기, 복합 SV 해석, VCF 정리
bash 12_refine_filter.sh             # 복합 SV 정제, genotype 필터링
bash 13_annotate.sh                  # 유전체 질환 CNV, 유전자와 빈도 주석
```

중간에 멈춰도 같은 명령을 다시 실행하면 이어서 진행합니다. 실패한 샘플은 끝난 작업을 재사용합니다.

## 01 단계 뒤에 확인할 것

`WORK_DIR/manifest.tsv`를 엑셀 등으로 열어 보세요. `status`가 `OK`나 `WARN`인 샘플만 실행합니다.

| 상태 | 예 |
|---|---|
| `FAIL` | 인덱스 없음, 잘린 파일, CRAM 3.1 형식, hg38이 아님, 같은 샘플이 두 폴더에 있음 |
| `WARN` | 폴더 이름과 헤더의 샘플 이름이 다름, 검증되지 않은 DRAGEN 버전 |

- GATK-SV는 샘플 이름에 영문자, 숫자, 밑줄만 허용하고, 한 이름이 다른 이름에 포함되면 안 됩니다
  (예: `S1`과 `S10`). 맞지 않는 이름은 새 `sample_id`로 바꾸며, 원래 이름은 `source_name`에 남습니다.
- DRAGMAP(오픈소스 DRAGEN 정렬기, 헤더의 `DRAGEN-OS`)으로 정렬한 샘플은 DRAGEN 3.7.8과 같게 처리합니다.
  잘못 soft-clip된 read를 BWA로 다시 정렬한 뒤 Scramble을 돌립니다. DRAGMAP은 GATK-SV의 공식 검증 목록에 없습니다.
- GATK-SV가 검증한 DRAGEN 버전은 3.4.12와 3.7.8입니다. 한 분석에 여러 버전을 섞지 않는 것이 좋습니다.
- samtools 1.22부터 기본으로 만드는 CRAM 3.1은 Manta와 Wham의 docker 이미지가 읽지 못합니다. BAM을 쓰거나
  `samtools view -C --output-fmt-option version=3.0`으로 변환하세요.
- 폴더 이름이 잘못된 샘플은 `config.sh`의 `SAMPLE_NAMES`에 "폴더이름 올바른이름"을 적은 파일을 지정하세요. 원본은 바꾸지 않습니다.
- 뺄 샘플(같은 사람의 중복, 손상된 파일 등)은 `config.sh`의 `EXCLUDE_SAMPLES`에 적으세요. 상태가 `EXCLUDED`가 되며 파일은 지우지 않습니다.
- NAS에 있는 샘플은 NAS를 마운트한 뒤 그 폴더를 `DATA_ROOTS`와 `COPY_FIRST` 양쪽에 적으세요. `02`가 한 명씩 복사해 실행하고
  끝나면 사본만 지웁니다. 다음에 `01`을 실행할 때도 NAS가 마운트되어 있어야 샘플이 목록에 남습니다.
- 나중에 샘플을 추가하고 `01`을 다시 실행해도 기존 `sample_id`는 유지됩니다.

## 결과

`WORK_DIR/evidence/<sample_id>/`에 샘플당 약 0.6GB가 남습니다. 다음 단계는 이 폴더만 사용합니다.
`outputs.json`이 있으면 그 샘플은 끝난 것입니다. 걸린 시간은 `WORK_DIR/timing.tsv`에 기록됩니다.

## 03 단계 뒤에 확인할 것 (수동)

`03`은 `02`가 끝난 샘플 전체를 함께 비교합니다. 샘플이 추가되면 다시 실행하세요.
`WORK_DIR/qc/`에서 아래 파일을 확인합니다. 스크립트는 표시만 하고 샘플을 자동으로 빼지 않습니다.

- `sample_review.tsv`: `flags`에 이유가 적힌 샘플을 살펴보고, 뺄 샘플은 `include`를 `no`로 바꾸세요.
  `batch`는 한 번에 분석할 묶음입니다. 100~500명이 권장이므로 150~200명이면 모두 `batch1`로 두면 됩니다.
- `cohort.ped`: 성별은 X, Y 염색체 depth로 정한 값입니다. 이수성이나 모자이크로 보이면 0입니다.
  가족 관계가 있으면 `config.sh`의 `FAMILY_PED`에 샘플 폴더 이름을 쓴 PED를 지정하세요.
  적어 둔 성별과 다르면 샘플이 바뀌었을 가능성으로 표시합니다.
- `ploidy_est/`: 염색체별 copy number 그림입니다.

표시 기준은 GATK-SV의 SampleQC 노트북을 따릅니다: coverage 30x 미만, WGD가 중앙값에서 6 MAD 초과,
non-diploid bin 500개 초과, caller별 SV 개수 이상치 30개 초과. 상염색체 copy number 1.8~2.2 범위는 여기서 추가한 기준입니다.
다시 실행해도 직접 고친 파일은 덮어쓰지 않고 `.new` 파일을 따로 만듭니다.

`04`를 실행하면 이 두 파일로 샘플과 batch가 확정됩니다. 그 뒤에 바꾸려면 `WORK_DIR/state` 폴더의 이름을 바꾸고 `04`부터 다시 하세요.

## 04~13 단계의 동작

각 단계의 입력은 Terra용 템플릿(`inputs/templates/terra_workspaces/cohort_mode`)에서 만듭니다. 설정값이 공식 파이프라인과 같습니다.
각 모듈의 결과 위치는 `WORK_DIR/state/`에, 로그와 결과는 `WORK_DIR/runs/<모듈>/<batch>/`에 있습니다.
입력이 같고 이미 끝난 모듈은 건너뜁니다. WDL을 고친 뒤 다시 돌리려면 `FORCE=1 bash 11_make_cohort_vcf.sh`처럼 실행하세요. 바뀐 작업만 다시 계산합니다. 공개 call set과의 비교 그림은 큰 벤치마크 자료가 필요해 생략합니다.
