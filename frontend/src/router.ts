import {ref} from 'vue'
import {api} from './api'
import PersonalHistory from './views/PersonalHistory.vue'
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
    ...Object.entries(homes).map(([role,path])=>({path:path+'/guide',component:()=>import('./views/Guide.vue'),meta:{role}})),
    ...['invite','requests','audit'].map(mode=>({path:'/admin/'+mode,component:mode==='audit'?()=>import('./views/Audit.vue'):()=>import('./views/Accounts.vue'),props:{mode},meta:{role:'BUSINESS_ADMIN',core:true}})),
    {path:'/user/requests',component:()=>import('./views/Accounts.vue'),props:{mode:'requests'},meta:{role:'CAMPUS_USER'}},
    ...Object.entries(homes).map(([role,path])=>({path:path+'/profile',component:()=>import('./views/Profile.vue'),meta:{role}})),
    {path:'/acceptor/history',component:PersonalHistory,meta:{role:'ACCEPTOR'}},
    {path:'/technician/history',component:PersonalHistory,meta:{role:'TECHNICIAN'}},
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
    ...['pending','verified'].map(section=>({path:'/admin/technician-qualifications/'+section,component:TechnicianQualifications,props:{section},meta:{role:'BUSINESS_ADMIN'}})),
    { path: '/admin/technician-qualifications', component: TechnicianQualifications, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/technician/assignments', component: TechnicianAssignments, meta: { role: 'TECHNICIAN' } },
    { path: '/technician/repairs', component: TechnicianRepairs, meta: { role: 'TECHNICIAN' } },
    { path: '/technician/qualifications', component: TechnicianQualifications, meta: { role: 'TECHNICIAN' } },
    { path: '/user/notifications', component: Notifications, meta: { role: 'CAMPUS_USER' } },
    { path: '/technician/notifications', component: Notifications, meta: { role: 'TECHNICIAN' } },
    { path: '/acceptor/notifications', component: Notifications, meta: { role: 'ACCEPTOR' } },
    { path: '/admin/notifications', component: Notifications, meta: { role: 'BUSINESS_ADMIN' } },
    { path: '/user/reports', component: FaultReports, meta: { role: 'CAMPUS_USER' } },
    {path:'/admin/public-facilities',redirect:'/admin/facilities'},
    ...Object.entries(homes).filter(([role])=>role!=='BUSINESS_ADMIN').map(([role, path]) => ({
      path: role === 'CAMPUS_USER' ? '/user/facilities' : path + '/public-facilities',
      component: Facilities,
      meta: { role },
    })),
    { path: '/:pathMatch(.*)*', redirect: '/' },
  ],
})

const required:Record<string,string>={'/admin/users': 'USER_READ', '/admin/grants': 'REGION_GRANT_READ', '/admin/technician-qualifications': 'TECHNICIAN_QUALIFICATION_REVIEW', '/admin/regions': 'REGION_READ', '/admin/gis': 'GIS_READ', '/admin/facilities': 'FACILITY_READ', '/admin/facilities/imports': 'FACILITY_IMPORT', '/admin/fault-categories': 'FAULT_CATEGORY_MANAGE', '/admin/fault-reports': 'FAULT_REPORT_READ', '/admin/work-orders': 'WORK_ORDER_READ_SCOPED', '/admin/acceptance': 'WORK_ORDER_ACCEPTANCE_MANAGE', '/admin/predictions': 'PREDICTION_READ', '/admin/alerts': 'ALERT_READ'}
export function canOpen(path:string){
  if(path.startsWith('/admin/technician-qualifications/'))path='/admin/technician-qualifications'
  return !required[path]||!!useAuth().session.permissions?.includes(required[path])
}
router.beforeEach(async to => {
  const auth = useAuth()
  if (!auth.ready) await auth.restore()
  const role = auth.session.roleCode
  if (!auth.authenticated || !role) return to.meta.public ? true : '/login'
  if (to.meta.public || to.meta.role !== role) return homes[role]
  if(to.meta.core && !await api.security().then(s=>s.core).catch(()=>false))return homes[role]
  if(!canOpen(to.path))return homes[role]
  return true
})

// Browser back/forward revisits the same entry. A fresh push gets its own view,
// even when its URL and history position match a discarded forward entry.
export const entryKey=ref('')
window.history.scrollRestoration='manual'
router.afterEach((to,from,failure)=>{
  if(failure)return
  const state=window.history.state
  const id=state?.campusEntry || crypto.randomUUID()
  if(!state?.campusEntry)window.history.replaceState({...state,campusEntry:id},'')
  entryKey.value=to.path+':'+id
  if(to.path!==from.path){
    const main=document.querySelector('main.main')
    main?.scrollTo(0,0)
    window.scrollTo(0,0)
  }
})
