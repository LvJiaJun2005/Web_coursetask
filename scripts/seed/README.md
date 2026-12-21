# D8 本地实施记录

WSL 工作目录为 ~/WisdomCampus。仅在本地操作。

## 12 月 16 日

数据库 campus_ops_db 已有 22 条成功迁移，app 下 72 张表。初查用户和业务管理员各一名，设施和工单均为零。四种角色为用户、维修人员、验收人员和业务管理员。沿用原有权限。

校园底图及衍生点位 © OpenStreetMap contributors，按 [ODbL 1.0](https://www.openstreetmap.org/copyright) 提供。使用[上理工校界](https://www.openstreetmap.org/relation/2411142)和[原始数据范围](https://api.openstreetmap.org/api/0.6/map?bbox=121.5458,31.2906,121.5546,31.2992)。GeoJSON 使用 WGS84 经度、纬度。入口包含门禁点，未确认对外开放情况。

在项目根目录运行以下命令重新生成预览。需要本地 Compose 数据库运行。

```bash
python3 scripts/seed/campus.py /tmp/d8-2411142.osm
python3 scripts/seed/prepare.py
```

94 个模拟设施取校内道路中点，最近具名建筑仅作参照。seedKey 是预览标识，不能代替系统设施编号。以上脚本只读数据库。类型检查、构建和底图 HTTP 检查通过。验收结果见 docs/d8/README.md。

授权前确认 8080 是本项目本地后端。python3 scripts/seed/authorize.py 将登录会话暂存在当前用户运行时目录，文件权限 0600。仅用于本地导入，结束后应注销并移除会话文件。授权本身不会执行导入。

## PC 校园地图
学校地点见[校方信息](https://xxgk.usst.edu.cn/xxbxqkylsyg/list.htm)。彩色底图使用 OpenStreetMap contributors 数据，适用 ODbL 1.0。北校区 relation/2411142，南校区 relation/2410532，基础学院 way/1570079633，复兴路 way/789786817。底图完整度取决于 OSM 标绘。复兴路校区内没有可用的道路要素。地图选择控制视野，统计仍按业务区域筛选。原 usst.geojson 仅为北校区点位预览的来源。


从 https://api.openstreetmap.org/api/0.6/map?bbox= 下载以下范围的 XML 到指定路径。运行 python3 scripts/seed/atlas.py 和 python3 scripts/seed/preview.py 重建地图与工作台插图。

- /tmp/d8-main.osm 对应 121.540,31.279,121.561,31.302
- /tmp/d8-basic.osm 对应 121.537,31.298,121.550,31.307
- /tmp/d8-2.osm 对应 121.447,31.206,121.464,31.22

## 本地初始化
仅限当前 WSL 开发环境。先备份数据库与附件，确认 8080 是本地应用并连接 Compose 55433 的 campus_ops_db。在项目根目录执行。

    python3 scripts/seed/authorize.py
    bash scripts/seed/seed-local.sh preview
    bash scripts/seed/seed-local.sh apply
    bash scripts/seed/verify-seed.sh
    python3 scripts/seed/predict.py

首次 preview 执行事务并回滚，序列可能产生空号。apply 通过业务服务创建记录，个人主目录 D8-USST-*.xlsx 保存随机密码，权限 0600，文件未加密。已有 D8_USST 和 22 个演示账号时跳过，不修复手工删除的数据。预测在提交后单独调用，使用固定幂等键。重新计算请到预测中心新建批次。

运行 bash scripts/seed/seed-local.sh retire-preview 演练停用。正式逻辑停用使用 bash scripts/seed/reset-seed.sh，两次确认并核对创建事务、区域和数量。修改过的批次可能拒绝停用。仅停用演示账号和设施，保留工单、验收、附件与审计，不会自动重新启用。

### 工作台与校园边界

军工路南北校区底图使用 main-boundaries.json 中的本地模拟边界，分别对应区域 7、8 的边界版本 2。校园总区域版本 4 由四个校区合并生成。补绘建筑保存在 frontend/src/views/campusReference.json，按用户提供的校园示意图估算，未实测。

重建 atlas.py 时会自动更新工作台预览。仅变更补绘建筑时可在项目根目录运行 python3 scripts/seed/preview.py 。静态文件不会自动发布数据库边界。发布新边界后需检查设施点位与当前区域、总边界的空间关系，复核因边界版本变化而失效的坐标。历史统计保留原边界版本。
