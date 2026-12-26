# LidAwake

덮개를 닫아도 Mac 이 잠들지 않게 하는 메뉴 막대 앱입니다. macOS 14 이상, Apple Silicon 용입니다.

## 설치

Xcode Command Line Tools 가 필요합니다.

```sh
./build.sh
```

빌드하고 자체 검사를 한 뒤 `/Applications/LidAwake.app` 에 설치하고 실행합니다. 켜 둔 상태에서 다시 실행해도 절전 방지가 끊기지 않고, 남은 시간만큼 이어서 켜집니다.

## 암호 없이 켜고 끄기

덮개 절전은 관리자 권한이 필요한 `pmset disablesleep` 으로 바꿉니다. 설정하지 않으면 켜고 끌 때마다 암호를 묻습니다. 묻지 않게 하려면 `sudo visudo -f /etc/sudoers.d/lidawake` 로 아래 한 줄을 추가하고 `<사용자>` 를 `whoami` 결과로 바꿉니다. 이 두 명령만 암호 없이 허용됩니다.

```
<사용자> ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
```

## 사용

| 메뉴 | 동작 |
|---|---|
| 켜기 (24시간) / 끄기 | 앱을 다시 열어도(더블클릭) 같은 동작을 합니다 |
| 이 시간만큼 켜기 | 30분 · 1시간 · 3시간 · 8시간 · 24시간 |
| 시간 지정… | `3`, `1.5`, `1:30`, `90분`, `2시간 30분` (최대 720시간) |
| 1시간 연장 | 켜져 있을 때 마감을 1시간 늦춥니다. 마감 10분 전 알림에서도 누를 수 있습니다 |
| 지금 화면 끄기 | 화면만 끄고 Mac 은 깨어 있습니다. 꺼져 있을 때 누르면 24시간 켜기도 함께 합니다 |

- 충전기 없이 배터리가 10% 이하가 되면 자동으로 꺼집니다. 이미 10% 이하일 때 직접 켜면 유지합니다.
- 아이콘이 삼각형 경고로 바뀌면 덮개 절전 설정이 실제 상태와 다르다는 뜻입니다. 메뉴의 "덮개 절전 다시 설정"을 누르세요.

## 자동화

```sh
open "lidawake://on?minutes=90"   # 90분 켜기. minutes 를 빼면 24시간
open "lidawake://off"
open "lidawake://toggle"
defaults read local.roamer.LidAwake deadline   # 마감 시각(epoch 초). 꺼져 있으면 오류
```

## 문제 해결

앱이 강제 종료되면 덮개를 닫아도 잠들지 않는 상태가 남을 수 있습니다. 앱을 다시 실행하면 원래대로 돌아가고, 직접 되돌리려면 아래 명령을 씁니다.

```sh
sudo pmset -a disablesleep 0
```

기록은 `~/Library/Logs/LidAwake.log` 에 남습니다.
