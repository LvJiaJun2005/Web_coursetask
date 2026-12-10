# D1-2 区域授权与授权链

## 区域模型
- regions 使用 parent_id 建立树形区域目录；D1 建立校园根区域，D2 在此基础上维护真实区域目录。
- 业务管理员的区域权限来自 region_grants，不来自客户端参数或 Session 中缓存的 regionScope。
- REGION 授权覆盖指定区域及其所有有效子区域；CAMPUS 授权覆盖全校。
- 每条授权记录保留授权者、被授权者、区域、权限代码、有效期、撤销时间和原因。

## 授权约束
- 仅 BUSINESS_ADMIN 可以管理区域授权。
- 创建授权必须具备 REGION_GRANT_CREATE，并且目标区域在授权者当前有效范围内。
- 被授权账号必须是另一个 ACTIVE 的 BUSINESS_ADMIN。
- 被委托权限必须是授权者当前有效权限的子集；未传 permissionCodes 时，默认委托授权者当前拥有的全部权限。
- 授权记录不能覆盖已有未撤销的重叠有效期授权。
- 撤销记录采用 revoked_at 标记，不删除历史；权限查询每次直接读取数据库，因此撤销后下一次请求即时生效。
- 越权区域使用 REGION_SCOPE_DENIED / 404，避免暴露区域是否存在。

## 初始业务管理员
一次性引导创建的首个 BUSINESS_ADMIN 同时获得一条系统标记的 CAMPUS 授权记录。它仍然只有 BUSINESS_ADMIN 一种业务角色；该授权用于启动初始授权链，不引入核心系统管理员角色。

## API
- GET /api/admin/region-grants
- POST /api/admin/region-grants
- POST /api/admin/region-grants/{id}/revocations

## D1-2 验收重点
- 初始业务管理员可授权其他业务管理员。
- 授权者不能授予自己没有的权限。
- 授权者不能授予自身区域范围之外的区域。
- 维修人员、验收人员和师生用户不能调用授权管理接口。
- 撤销后被授权管理员下一次访问该区域必须失败。
