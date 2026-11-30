# Meme Snatcher MCP

Codex와 Claude에서 짤을 찾아 답변에 넣을 수 있어요. Node.js가 필요합니다. 기본 짤은 이 ZIP에 들어 있고 인터넷 검색이나 API 키 없이 사용할 수 있어요.

## Codex에 연결하기

ZIP을 풀고 그 폴더에서 PowerShell을 열어 다음 명령을 실행하세요.

```powershell
$server = (Resolve-Path -LiteralPath './tools/meme-snatcher-mcp.mjs').Path
codex mcp add --env "APPDATA=$env:APPDATA" meme_snatcher -- node $server
```

새 Codex 세션에서 “합격했다 ㅋㅋ 다들 내 아이디어 인정해줬다” 같은 가벼운 메시지를 써보세요. 대화 중 상황에 맞는 답장 짤을 자연스럽게 붙이도록 하려면 해당 프로젝트의 `AGENTS.md`에 아래 문구를 추가할 수 있어요.

> 사용자가 짤을 요청하면 `find_reaction_meme`의 `requested` 톤과 `auto` 범위를 사용해. 인용한 짤을 찾아 달라고 하면 그 대사나 별칭으로 검색해. 가벼운 대화에서 밈 대사를 인용하면 분위기를 읽는 단서로 삼아. 이어 갈 반응이 떠오르면 `인정`처럼 가장 잘 맞는 반응 하나로 `casual`, `local` 검색을 한 번 해. 사용자가 이미 쓴 밈과 같은 대사·펀치라인의 변형은 건너뛰어. 맥락에 꼭 맞는 특정 장면을 서랍 밖에서 찾아야 할 때는 `auto`를 사용할 수 있어. 맞는 후보가 있을 때만 Markdown 하나를 답변에 넣고, 없으면 문장으로 이어 가. 공식 문서·기술 설명·민감한 대화는 글로만 답해 줘.

## Claude에 연결하기

Meme Snatcher 소스 프로젝트를 Claude Code에서 열면 `.mcp.json`의 `meme_snatcher`를 발견합니다. 처음에는 프로젝트 서버에 대한 승인 안내가 표시될 수 있어요. ZIP으로 설치했다면 MCP 파일의 전체 경로를 지정해, 사용할 프로젝트에서 `claude mcp add --transport stdio --scope local meme_snatcher -- node "C:/path/to/tools/meme-snatcher-mcp.mjs"`를 실행하세요. 연결 상태는 `/mcp`에서 확인할 수 있어요.

Claude Desktop에서는 앱의 로컬 MCP 설정인 `%APPDATA%\Claude\claude_desktop_config.json`의 `mcpServers`에 `meme_snatcher`를 추가하세요. `command`에는 `node.exe`의 전체 경로를, `args` 배열에는 압축을 푼 `tools/meme-snatcher-mcp.mjs`의 전체 경로를 지정하면 돼요. 설정을 저장한 뒤 Claude Desktop을 다시 열면 연결을 확인할 수 있어요.

## 웹 검색과 피드백

“우는 짤 하나 보여줘”처럼 짤을 요청하면 기본 짤과 즐겨찾기를 먼저 찾고, 없으면 실행 중인 Windows 앱의 웹 검색으로 이어집니다. 웹에서 바로 찾거나 서랍에서만 찾도록 따로 요청할 수도 있어요. Google 이미지 검색은 앱에서 연결한 SerpApi 설정을 사용해요. 그림과 GIF가 답변에 표시되는 방식은 사용하는 화면에 따라 달라요.

추천한 짤에 “이게 딱이야”, “다른 장면이야”, “망했어요는 스타리그 마인 장면이야”처럼 명확히 답하면 Codex가 앱에 피드백을 기록할 수 있어요. Codex 설정에 따라 저장 승인 요청이 표시될 수 있어요. 다음에는 앱 검색과 MCP가 같은 규칙을 사용해요. 앱과 연결된 추천의 피드백은 앱을 닫기 전에 기록하세요. 저장된 규칙은 앱을 재실행해도 유지돼요.

연결을 해제하려면 `codex mcp remove meme_snatcher`를 실행하세요. 예시 짤의 출처는 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)에서 볼 수 있어요.
