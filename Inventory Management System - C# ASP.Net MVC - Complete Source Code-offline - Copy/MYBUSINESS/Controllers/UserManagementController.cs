using System.Linq;
using System.Web.Mvc;
using MYBUSINESS.CustomClasses;
using MYBUSINESS.Models;

namespace MYBUSINESS.Controllers
{
    [AllowAnonymous]
    public class UserManagementController : Controller
    {
        [HttpGet]
        public ActionResult Workspace()
        {
            if (!ManagedInventory.Enabled) return HttpNotFound();
            return View();
        }

        [HttpPost, ValidateAntiForgeryToken]
        public ActionResult Logout()
        {
            Session.Clear();
            Session.Abandon();
            return RedirectToAction("Login");
        }

        [HttpGet]
        public ActionResult Login()
        {
            return View();
        }

        [HttpPost]
        [ValidateAntiForgeryToken]
        public ActionResult Login(string Login, string Password)
        {
            bool managed = ManagedInventory.Enabled;
            if (managed) Session.Clear();
            if (string.IsNullOrWhiteSpace(Login) || string.IsNullOrWhiteSpace(Password))
            {
                ViewBag.Error = "Login and password are required.";
                return View();
            }

            string id = null;
            if (managed)
            {
                if (!ManagedInventory.DirectoryMap().TryGetValue(Login, out id))
                    return InvalidLogin();
            }
            bool enrolled = managed && TenantEnrollment.Enabled(id);
            if (enrolled && !TenantEnrollment.Verify(id, Login, Password)) return InvalidLogin();
            var encrypted = enrolled ? TenantEnrollment.Marker : Encryption.Encrypt(Password, "d3A#");
            using (var db = managed ? new BusinessContext("name=Inventory." + id) : new BusinessContext())
            {
                var employee = db.Employees.FirstOrDefault(e => e.Login == Login && e.Password == encrypted);
                if (employee == null || (enrolled && employee.Id != 1)) return InvalidLogin();
                if (managed)
                {
                    var policy = ManagedInventory.History(id).LastOrDefault();
                    if (employee.Login != Login || employee.IsActive != 1 || policy == null || !policy.Access)
                        return InvalidLogin();
                    Session["Inventory.Customer"] = id;
                }
                Session["CurrentUser"] = employee;
                return managed ? RedirectToAction("Workspace") : RedirectToAction("Index", "Home");
            }
        }

        private ActionResult InvalidLogin()
        {
            ViewBag.Error = "Invalid login or password.";
            return View("Login");
        }
    }
}
