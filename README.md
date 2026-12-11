# PUP 체크

FedEx 운송장 바코드를 폰 카메라로 찍으면 PUP(픽업) 스캔이 들어갔는지 바로 보여 주는 앱이에요.

- 초록 **PUP OK**: 픽업 시각·장소 표시, "픽업 확인" 음성
- 빨강 **PUP 없음**: 최근 상태 표시, 진동과 "픽업 없음" 음성
- 주황 **조회 안 됨**: 번호가 아직 FedEx에 없거나 오류, 새로고침 버튼으로 다시 조회
- 같은 번호를 두 번 찍으면 "이미 스캔함"
- 메뉴: 번호 직접 입력 / PUP 없는 번호 복사(엑셀·카톡 붙여넣기) / 목록 지우기 / 설정

## 1. FedEx API 키 받기 (무료)
1. developer.fedex.com 에 가입하고 로그인
2. My Projects → Create API Project → **Track API** 선택
3. 프로젝트가 만들어지면 **API Key**와 **Secret Key**가 나와요
   - 처음 키는 테스트(Sandbox)용이에요. 실제 운송장을 조회하려면 운영(Production) 키가 필요해요.

## 2. APK 빌드
1. GitHub에 새 저장소 `pup-check`를 만들어요
2. 이 폴더 전체를 GitHub Desktop으로 올려요 (`.github` 폴더도 꼭 같이)
3. Actions 탭 → Build APK가 끝나면 아래 **pup-check-apk**를 받아서 압축을 풀면 APK가 있어요

## 3. 처음 실행
앱을 처음 켜면 설정 화면이 나와요. API Key·Secret Key를 넣고 **연결 테스트** → 저장.
