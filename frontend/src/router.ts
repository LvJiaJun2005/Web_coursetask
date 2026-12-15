import { createRouter, createWebHistory } from 'vue-router'
import { useAuth } from './auth'
import Login from './views/Login.vue'
import Home from './views/Home.vue'
import Users from './views/Users.vue'
import Grants from './views/Grants.vue'
import Directory from './views/Directory.vue'
import Facilities from './views/Facilities.vue'
import FacilityImports from './views/FacilityImports.vue'
import FaultCategories from './views/FaultCategories.vue'
import FaultReports from './views/FaultReports.vue'
import WorkOrders from './views/WorkOrders.vue'
import TechnicianAssignments from './views/TechnicianAssignments.vue'
import TechnicianRepairs from './views/TechnicianRepairs.vue'
import TechnicianQualifications from './views/TechnicianQualifications.vue'
import Notifications from './views/Notifications.vue'
import AcceptanceDesk from './views/AcceptanceDesk.vue'
import AdminAcceptance from './views/AdminAcceptance.vue'
import GisDashboard from './views/GisDashboard.vue'
import Alerts from './views/Alerts.vue'
import Predictions from './views/Predictions.vue'
import type { Role } from './api'
export const homes: Record<Role, string> = {
  CAMPUS_USER: '/campus', BUSINESS_ADMIN: '/admin', TECHNICIAN: '/technician', ACCEPTOR: '/acceptor',
}
export const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: '/', redirect: '/login' },
    { path: '/login', component: Login, meta: { public: true } },
    ...Object.entries(homes).map(([role, path]) => ({ path, component: Home, meta: { role } })),
    { path: '/admin/users', component: Users, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/grants', component: Grants, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/regions', component: Directory, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/facilities', component: Facilities, meta: { role: 'BUSINESS_ADMIN', management: true } },
    { path: '/admin/facilities/imports', component: FacilityImports, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/fault-categories', component: FaultCategories, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/fault-reports', component: FaultReports, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/work-orders', component: WorkOrders, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/predictions', component: Predictions, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/alerts', component: Alerts, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/acceptance', component: AdminAcceptance, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/gis', component: GisDashboard, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/gis/map', component: GisDashboard, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/admin/gis/heatmap', component: GisDashboard, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/campus/gis', component: GisDashboard, meta: { role: 'CAMPUS_USER' } },
    { path: '/technician/gis', component: GisDashboard, meta: { role: 'TECHNICIAN' } },
    { path: '/acceptor/gis', component: GisDashboard, meta: { role: 'ACCEPTOR' } },
    { path: '/acceptor/work-orders', component: AcceptanceDesk, meta: { role: 'ACCEPTOR' } },
    { path: '/admin/technician-qualifications', component: TechnicianQualifications, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/technician/assignments', component: TechnicianAssignments, meta: { role: 'TECHNICIAN' } },
    { path: '/technician/repairs', component: TechnicianRepairs, meta: { role: 'TECHNICIAN' } },
    { path: '/technician/qualifications', component: TechnicianQualifications, meta: { role: 'TECHNICIAN' } },
    { path: '/user/notifications', component: Notifications, meta: { role: 'CAMPUS_USER' } },
    { path: '/technician/notifications', component: Notifications, meta: { role: 'TECHNICIAN' } },
    { path: '/acceptor/notifications', component: Notifications, meta: { role: 'ACCEPTOR' } },
    { path: '/admin/notifications', component: Notifications, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/user/reports', component: FaultReports, meta: { role: 'CAMPUS_USER' } },
    ...Object.entries(homes).map(([role,path])=>({path: role==='CAMPUS_USER'?'/user/facilities':path+'/public-facilities',component:Facilities,meta:{role}})),
    { path: '/:pathMatch(.*)*', redirect: '/' },
  ],
})
router.beforeEach(async to => {
  const auth = useAuth()
  if (!auth.ready) await auth.restore()
  const role = auth.session.roleCode
  if (!auth.authenticated || !role) return to.meta.public ? true : '/login'
  if (to.meta.public || to.meta.role !== role) return homes[role]
  return true
})
