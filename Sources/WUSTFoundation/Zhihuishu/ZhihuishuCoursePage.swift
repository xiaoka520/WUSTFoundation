#if canImport(WebKit)
import Foundation
import WebKit

/// The official application owns request encoding, pagination and selection of the
/// current enrollment. Only project list responses. Never read headers, request
/// bodies, reminder messages, question text or answer records.
enum ZHSCoursePage {
    enum List: String {
        case shared, flipped, work, exam, sharedWork, sharedExam
    }

    static let directory = URL(string: "https://onlineweb.zhihuishu.com/onlinestuh5")!
    static let flipped = "https://wenda.zhihuishu.com/stu/courseInfo/homeworkExam/"
    static let shared = "https://onlineexamh5new.zhihuishu.com/stuExamWeb.html"

    static let lists = #"""
    (() => {
      const paths = {
        'onlineweb.zhihuishu.com': {
          'onlineservice-api.zhihuishu.com/gateway/t/v1/student/course/share/queryShareCourseInfo':'shared',
          'hike-teaching-api.zhihuishu.com/gateway/t/v1/student/online/course/getCourseList':'flipped'
        },
        'wenda.zhihuishu.com': {
          'hiexam-server.zhihuishu.com/zhsathome/homeworkUser/List':'work',
          'hike-examstu.zhihuishu.com/zhsathome/examStu/List':'exam'
        },
        'onlineexamh5new.zhihuishu.com': {
          'studentexam-api.zhihuishu.com/studentExam/gateway/t/v1/student/getStudentHomework':'sharedWork',
          'taurusexam-api.zhihuishu.com/taurusExam/gateway/t/v1/student/getStudentFinalExam':'sharedExam'
        }
      }[location.host];
      if (!paths || location.protocol !== 'https:') return;
      // Read the official list destination before WebKit applies popup policy.
      // No other window target is accepted or stored.
      if (location.host === 'onlineweb.zhihuishu.com') {
        const open = window.open;
        window.open = function(target, ...args) {
          if (typeof target === 'string') {
            const url = new URL(target, location.href);
            if (url.href.startsWith('https://onlineexamh5new.zhihuishu.com/stuExamWeb.html#/webExamList?recruitId=')) {
              window.wfSharedListURL = url.href;
              return null;
            }
          }
          return open.call(this, target, ...args);
        };
      }
      const queues = Object.create(null);
      window.wfTakeList = key => queues[key]?.shift() ?? '';
      if (location.host === 'onlineexamh5new.zhihuishu.com') {
        window.wfPendingLists = () => {
          if (!location.hash.startsWith('#/webExamList?recruitId=')) return -1;
          if (document.querySelector('#examStateTabYsj.cur')) return -1;
          return (queues.sharedWork?.length ? 1 : 0) | (queues.sharedExam?.length ? 2 : 0);
        };
      }
      const str = v => v == null ? null : String(v);
      const num = v => v == null || v === '' ? null : Number(v);
      function project(key, root) {
        const d = root.rt;
        let list, total, next;
        if (key === 'shared') {
          if (+root.code !== 200) return;
          list = root.result.courseOpenDtos;
          total = num(root.result.totalCount);
        } else {
          if (+root.status !== 200) return;
          switch (key) {
            case 'flipped': list = d.pageList; total = num(d.totalCount); break;
            case 'work': case 'exam':
              list = d.list;
              // Empty flip exam lists carry an explicit null count.
              total = d.rowCount === null && Array.isArray(list) && list.length === 0 ? 0 : num(d.rowCount);
              break;
            case 'sharedExam':
              list = d && !Array.isArray(d) && Object.keys(d).length === 0 ? [] : d;
              break;
            case 'sharedWork':
              if (+root.code === -1 || +root.code === -3) return;
              next = num(d.next);
              if (next == null) return;
              list = d.studentHomeworkList;
              if (next === -1 && list === undefined && Object.keys(d).length === 1) list = [];
              break;
          }
        }
        if (!Array.isArray(list)) return;
        const rows = list.map(r => {
          const course = str(r.courseId);
          if (key === 'shared' || key === 'flipped')
            return {course, name:r.courseName, recruit:str(r.recruitId)};
          if (key === 'work' || key === 'exam')
            return {course, id:str(r.homeworkId), name:r.title, start:str(r.startTime), end:str(r.endTime),
                    status:num(r.status), closed:num(r.isEndSubmit), ended:num(r.examDateStatus),
                    late:num(r.isHomeworkDelay), duration:num(r.examDuration)};
          return {course, id:str(r.id ?? r.examId), name:r.examName, start:str(r.startTime),
                  end:str(r.endDate), duration:num(r.limitTime)};
        });
        return JSON.stringify({rows,total,next});
      }
      const send = XMLHttpRequest.prototype.send;
      function loaded() {
        if (!this.responseURL) return;
        const url = new URL(this.responseURL);
        const key = paths[url.host + url.pathname];
        if (!key || url.protocol !== 'https:') return;
        const queue = queues[key] ??= [];
        try {
          const response = this.responseType === 'json' ? this.response : JSON.parse(this.responseText);
          if (this.status !== 200) { queue.push('http'); return; }
          if (+(key === 'shared' ? response.code : response.status) !== 200) {
            queue.push('rejected'); return;
          }
          queue.push(project(key,response) || 'structure');
        } catch { queue.push('invalid'); }
      }
      XMLHttpRequest.prototype.send = function(...args) {
        this.addEventListener('load',loaded,{once:true});
        return send.apply(this,args);
      };
    })();
    """#

    static let openShared = #"""
    const links = document.querySelectorAll('a[href*="recruitId="]');
    for (const link of links) {
      if (link.href.match(/[?&]recruitId=([0-9]+)/)?.[1] !== batch) continue;
      const menu = link.closest('ul');
      if (!menu) continue;
      const button = [...menu.children].find(el => el.tagName === 'LI' &&
        (el.textContent.replace(/\s/g,'') === '作业考试' ||
         el.querySelector('use')?.getAttribute('xlink:href') === '#iconzuoyekaoshi1'));
      if (!button) continue;
      window.wfSharedListURL = '';
      button.click();
      return true;
    }
    return false;
    """#

    static let advance = #"""
    const visible = el => el.getClientRects().length > 0;
    const find = (selector, label) => [...document.querySelectorAll(selector)]
      .find(el => visible(el) && el.innerText.trim() === label);
    if (action === 'examTab') {
      const tab = find('[role=tab],.ant-tabs-tab','考试');
      if (!tab) return false;
      tab.click(); return true;
    }
    if (action === 'exam' || action === 'work') {
      const button = [...document.querySelectorAll('.ant-pagination-next:not(.ant-pagination-disabled)')].find(visible);
      if (!button) return false;
      button.click(); return true;
    }
    if (action === 'sharedWork') {
      window.scrollTo(0,document.documentElement.scrollHeight);
      return true;
    }
    const label = action === 'shared' ? '共享课' : '翻转课';
    const sections = [...document.querySelectorAll('div,section')].filter(el => {
      if (!visible(el) || !el.innerText.trim().startsWith(label)) return false;
      return [...el.querySelectorAll('span')].some(s => visible(s) && s.innerText.trim() === '查看更多');
    });
    const section = sections[sections.length - 1];
    if (!section) return false;
    const more = [...section.querySelectorAll('span')].find(s => visible(s) && s.innerText.trim() === '查看更多');
    more.click(); return true;
    """#
}

extension ZHSCoursePage {
    /// Only the two official service handshakes may return to the current enrollment.
    static func permitsSharedLogin(_ url: URL, returningTo list: URL) -> Bool {
        guard list.absoluteString.hasPrefix(shared + "#/webExamList?recruitId=") else { return false }

        func parameters(_ url: URL, paths: Set<String>) -> [URLQueryItem]? {
            guard let c = URLComponents(url: url, resolvingAgainstBaseURL: false),
                  c.scheme == "https", c.user == nil, c.password == nil, c.port == nil,
                  c.fragment == nil, let host = c.host,
                  paths.contains(host + c.percentEncodedPath) else { return nil }
            return c.queryItems
        }

        let passport = Set(["passport.zhihuishu.com", "passport.zhihuishu.com/", "passport.zhihuishu.com/login"])
        let services = Set(["studentexam-api.zhihuishu.com/studentExam/gateway/f/v1/gologin/login",
                            "taurusexam-api.zhihuishu.com/taurusExam/gateway/f/v1/gologin/login"])
        var service = url
        if let items = parameters(url, paths: passport) {
            guard items.count == 1, items.first?.name == "service",
                  let raw = items.first?.value, let target = URL(string: raw) else { return false }
            service = target
        }
        guard let items = parameters(service, paths: services),
              items.filter({ $0.name == "fromurl" }).count == 1,
              items.allSatisfy({ $0.name == "fromurl" || $0.name == "ticket" }),
              let target = items.first(where: { $0.name == "fromurl" })?.value else { return false }
        return target == list.absoluteString
    }
}
#endif
