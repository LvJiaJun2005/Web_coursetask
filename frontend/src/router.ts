import { createRouter, createWebHistory } from 'vue-router'
import { useAuth } from './auth'
import type { Role } from './api'

// Keep route views out of the initial bundle. GIS, charts and the D7 workbenches
// are downloaded only when an authorized user navigates to those pages.
const Login = () => import('./views/Login.vue')
const Home = () => import('./views/Home.vue')
const Users = () => import('./views/Users.vue')
const Grants = () => import('./views/Grants.vue')
const Directory = () => import('./views/Directory.vue')
const Facilities = () => import('./views/Facilities.vue')
const FacilityImports = () => import('./views/FacilityImports.vue')
const FaultCategories = () => import('./views/FaultCategories.vue')
const FaultReports = () => import('./views/FaultReports.vue')
const WorkOrders = () => import('./views/WorkOrders.vue')
const TechnicianAssignments = () => import('./views/TechnicianAssignments.vue')
const TechnicianRepairs = () => import('./views/TechnicianRepairs.vue')
const TechnicianQualifications = () => import('./views/TechnicianQualifications.vue')
const Notifications = () => import('./views/Notifications.vue')
const AcceptanceDesk = () => import('./views/AcceptanceDesk.vue')
const AdminAcceptance = () => import('./views/AdminAcceptance.vue')
const GisDashboard = () => import('./views/GisDashboard.vue')
const Alerts = () => import('./views/Alerts.vue')
const Predictions = () => import('./views/Predictions.vue')

export const homes: Record<Role, string> = {
  CAMPUS_USER: '/campus',
  BUSINESS_ADMIN: '/admin',
  TECHNICIAN: '/technician',
  ACCEPTOR: '/acceptor',
}

export const router = createRouter({
  history: createWebHistory(),
  routes: [
    { path: '/', redirect: '/login' },
    { path: '/login', component: Login, meta: { public: true } },
    ...Object.entries(homes).map(([role, path]) => ({
      path,
      component: Home,
      meta: { role },
    })),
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
    ...Object.entries(homes).map(([role, path]) => ({
      path: role === 'CAMPUS_USER' ? '/user/facilities' : path + '/public-facilities',
      component: Facilities,
      meta: { role },
    })),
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
