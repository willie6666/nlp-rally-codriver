# 開發環境：Python + uv + Google Colab CLI + AWS CLI
# 用法：在專案根目錄執行 `nix-shell`
{ pkgs ? import <nixpkgs> { } }:

let
  python = pkgs.python313;
  colabCliVersion = "0.8.1";
in
pkgs.mkShell {
  packages = [
    python
    pkgs.uv
    pkgs.openssh # colab ssh 需要本機 ssh client
    pkgs.git
    pkgs.curl
    pkgs.jq
    pkgs.awscli2 # nlu/aws/train_aws.sh 開 GPU VM 訓練
  ];

  # 讓 pip/uv 裝的 manylinux wheel（numpy 等）在 NixOS 上找得到 C 函式庫
  LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [
    pkgs.stdenv.cc.cc.lib
    pkgs.zlib
  ];

  # uv 不自己下載 Python，一律用 Nix 提供的
  UV_PYTHON_DOWNLOADS = "never";

  shellHook = ''
    # torch 的 CUDA 要找到 NixOS 的顯示卡驅動（libcuda.so）
    export LD_LIBRARY_PATH=/run/opengl-driver/lib:$LD_LIBRARY_PATH
    if [ ! -d .venv ]; then
      echo ">> 建立 .venv"
      uv venv --quiet --python ${python}/bin/python3 .venv
    fi
    touch .venv/.gdignore  # 別讓 Godot 掃描虛擬環境
    source .venv/bin/activate

    if ! colab version 2>/dev/null | grep -q "${colabCliVersion}"; then
      echo ">> 安裝 google-colab-cli==${colabCliVersion}"
      uv pip install --quiet "google-colab-cli==${colabCliVersion}"
    fi

    echo ">> $(python --version)，colab CLI $(colab version 2>/dev/null)"
  '';
}
