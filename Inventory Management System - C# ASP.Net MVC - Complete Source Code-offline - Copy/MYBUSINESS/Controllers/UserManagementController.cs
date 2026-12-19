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
            if (string.IsNullOrWhiteSpace(Login) || string.IsNullOrWhiteSpace(Password))
            {
                ViewBag.Error = "Login and password are required.";
                return View();
            }

            var encrypted = Encryption.Encrypt(Password, "d3A#");
            string id = null;
            bool managed = ManagedInventory.Enabled;
            if (managed)
            {
                Session.Clear();
                if (!ManagedInventory.DirectoryMap().TryGetValue(Login, out id))
                    return InvalidLogin();
            }
            using (var db = managed ? new BusinessContext("name=Inventory." + id) : new BusinessContext())
            {
                var employee = db.Employees.FirstOrDefault(e => e.Login == Login && e.Password == encrypted);
                if (employee == null) return InvalidLogin();
                if (managed)
                {
                    var policy = ManagedInventory.History(id).LastOrDefault();
                    if (employee.Login != Login || employee.IsActive != 1 || policy == null || !policy.Active)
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
