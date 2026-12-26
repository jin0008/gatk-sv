# 로컬 PC에서 GATK-SV joint calling 실행하기

클라우드(Terra) 없이 리눅스 PC 한 대에서 GATK-SV를 단계별로 실행하는 스크립트입니다.
각 스크립트는 기존 WDL 모듈을 [miniwdl](https://miniwdl.readthedocs.io)과 docker로 그대로 실행합니다.
WDL 파일은 고치지 않습니다. 현재 00~02 단계까지 있습니다.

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

bash 00_setup.sh                     # 리소스 약 23GB와 docker 이미지 다운로드, 동작 시험
bash 01_manifest.sh                  # 샘플 찾기와 검사
bash 02_sample_evidence.sh --limit 1 # 먼저 1명으로 시간과 디스크 사용량 확인
bash 02_sample_evidence.sh           # 나머지 전체 (끝난 샘플은 건너뜀)
bash 02_sample_evidence.sh --status  # 진행 상황
```

중간에 멈춰도 같은 명령을 다시 실행하면 이어서 진행합니다. 실패한 샘플은 끝난 작업을 재사용합니다.

## 01 단계 뒤에 확인할 것

`WORK_DIR/manifest.tsv`를 엑셀 등으로 열어 보세요. `status`가 `OK`나 `WARN`인 샘플만 실행합니다.

| 상태 | 예 |
|---|---|
| `FAIL` | 인덱스 없음, 잘린 파일, hg38이 아님, 같은 샘플이 두 폴더에 있음 |
| `WARN` | 폴더 이름과 헤더의 샘플 이름이 다름, 검증되지 않은 DRAGEN 버전 |

- GATK-SV는 샘플 이름에 영문자, 숫자, 밑줄만 허용하고, 한 이름이 다른 이름에 포함되면 안 됩니다
  (예: `S1`과 `S10`). 맞지 않는 이름은 새 `sample_id`로 바꾸며, 원래 이름은 `source_name`에 남습니다.
- DRAGMAP(오픈소스 DRAGEN 정렬기, 헤더의 `DRAGEN-OS`)으로 정렬한 샘플은 DRAGEN 3.7.8과 같게 처리합니다.
  잘못 soft-clip된 read를 BWA로 다시 정렬한 뒤 Scramble을 돌립니다. DRAGMAP은 GATK-SV의 공식 검증 목록에 없습니다.
- GATK-SV가 검증한 DRAGEN 버전은 3.4.12와 3.7.8입니다. 한 분석에 여러 버전을 섞지 않는 것이 좋습니다.
- 나중에 샘플을 추가하고 `01`을 다시 실행해도 기존 `sample_id`는 유지됩니다.

## 결과

`WORK_DIR/evidence/<sample_id>/`에 샘플당 약 0.6GB가 남습니다. 다음 단계는 이 폴더만 사용합니다.
`outputs.json`이 있으면 그 샘플은 끝난 것입니다. 걸린 시간은 `WORK_DIR/timing.tsv`에 기록됩니다.
