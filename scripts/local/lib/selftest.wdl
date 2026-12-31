version 1.0

task selftest {
  input {
    String image
  }
  command <<<
    set -euo pipefail
    samtools --version | head -1
  >>>
  output {
    String tool = read_string(stdout())
  }
  runtime {
    docker: image
    cpu: 1
    memory: "1 GiB"
  }
}
